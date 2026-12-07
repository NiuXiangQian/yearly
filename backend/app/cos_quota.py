"""Keep Yearly's COS standard storage within its temporary capacity limit."""

import logging
from dataclasses import dataclass
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

from fastapi import HTTPException
from qcloud_cos.cos_exception import CosException, CosServiceError
from sqlalchemy import func, select
from sqlalchemy.exc import SQLAlchemyError

from .cos_storage import DEEP_ARCHIVE
from .db import SessionLocal, now
from .models import DisplayPreview, Media, MediaFile, UploadTask, VideoPreview
from .storage import verify_object

log = logging.getLogger(__name__)
STANDARD_LIMIT = 48 * 1024**3
CHECK_INTERVAL = 60
UPLOAD_QUIET_PERIOD = timedelta(minutes=10)
SHANGHAI = ZoneInfo("Asia/Shanghai")


@dataclass(frozen=True)
class QuotaResult:
    standard_bytes: int
    archive_bytes: int
    archive_count: int


def archive_candidates(db, standard):
    def ready_in_cos(key, size):
        return bool(key and size > 0 and standard.get(key) == size)

    rows = db.execute(
        select(MediaFile, DisplayPreview, VideoPreview)
        .join(Media, Media.id == MediaFile.media_id)
        .join(DisplayPreview, DisplayPreview.sha256 == MediaFile.sha256)
        .outerjoin(VideoPreview, VideoPreview.sha256 == MediaFile.sha256)
        .where(
            Media.purpose == "memory",
            Media.status.in_(("active", "deleted")),
            MediaFile.oss_object_key.like("originals/%"),
            MediaFile.file_role.in_(("original", "live_video")),
            MediaFile.upload_status == "complete",
            DisplayPreview.status == "ready",
        )
    )
    for original, display, video in rows:
        if not ready_in_cos(original.oss_object_key, original.file_size):
            continue
        if not ready_in_cos(display.thumbnail_key, display.thumbnail_size):
            continue
        if original.mime_type.startswith("video/"):
            if not video or video.status != "ready" or not ready_in_cos(video.object_key, video.file_size):
                continue
        elif not ready_in_cos(display.image_key, display.image_size):
            continue
        yield original


def select_overage(candidates, overage):
    selected = []
    best_crossing = None
    for original in sorted(candidates, key=lambda file: (-file.file_size, file.id)):
        difference = original.file_size - overage
        if difference > 0:
            if best_crossing is None or difference < best_crossing[0]:
                best_crossing = (difference, len(selected), original)
            continue
        selected.append(original)
        overage -= original.file_size
        if overage == 0:
            return selected
    if best_crossing:
        _, prefix_length, last = best_crossing
        return [*selected[:prefix_length], last]
    return selected


def balance_standard_storage(storage, *, apply=True, stopping=None):
    if storage.has_version_history():
        raise RuntimeError("COS 标准容量控制要求存储桶未启用版本控制")

    standard = {}
    restored_bytes = 0
    for item in storage.list_objects():
        storage_class = item.get("StorageClass", "STANDARD")
        size = int(item["Size"])
        if storage_class == "STANDARD":
            standard[item["Key"]] = size
        elif storage_class in ("ARCHIVE", DEEP_ARCHIVE) and item.get("RestoreStatus") == "DONE":
            restored_bytes += size
    standard_bytes = sum(standard.values()) + restored_bytes + storage.standard_multipart_bytes()
    if standard_bytes < STANDARD_LIMIT:
        return QuotaResult(standard_bytes, 0, 0)

    with SessionLocal() as db:
        selected = select_overage(
            archive_candidates(db, standard), standard_bytes - STANDARD_LIMIT + 1,
        )

    archive_bytes = archive_count = 0
    for original in selected:
        if stopping is not None and stopping.is_set():
            break
        if apply:
            source = storage.object_headers(original.oss_object_key)
            if source.get("x-cos-storage-class", "STANDARD") != "STANDARD":
                continue
            verify_object(original, storage.integrity(source))
            archived = storage.deep_archive(original.oss_object_key, source)
            verify_object(original, storage.integrity(archived))
            if archived.get("x-cos-storage-class") != DEEP_ARCHIVE:
                raise RuntimeError(f"COS 未确认原件 {original.id} 已转深度归档")
            log.info("Original deep archived: file=%s bytes=%s", original.id, original.file_size)
        archive_bytes += original.file_size
        archive_count += 1
    return QuotaResult(standard_bytes, archive_bytes, archive_count)


def save_upload_checkpoint(path, checked_through):
    path.parent.mkdir(parents=True, exist_ok=True)
    pending = path.with_suffix(".tmp")
    pending.write_text(checked_through.isoformat(), encoding="utf-8")
    pending.replace(path)


def watch_standard_quota(storage_factory, stopping, until, checkpoint):
    storage = storage_factory()
    try:
        checked_through = datetime.fromisoformat(checkpoint.read_text(encoding="utf-8"))
    except FileNotFoundError:
        # On first enablement, pick up uploads still within the quiet period.
        checked_through = now() - UPLOAD_QUIET_PERIOD
        save_upload_checkpoint(checkpoint, checked_through)

    while not stopping.is_set() and datetime.now(SHANGHAI).date() < until:
        wait_seconds = CHECK_INTERVAL
        try:
            with SessionLocal() as db:
                last_upload = db.scalar(
                    select(func.max(UploadTask.updated_at)).where(UploadTask.status == "complete")
                )
            if last_upload and last_upload > checked_through:
                due_in = (last_upload + UPLOAD_QUIET_PERIOD - now()).total_seconds()
                if due_in > 0:
                    wait_seconds = min(CHECK_INTERVAL, due_in)
                else:
                    result = balance_standard_storage(storage, stopping=stopping)
                    if stopping.is_set():
                        return
                    save_upload_checkpoint(checkpoint, last_upload)
                    checked_through = last_upload
                    remaining = result.standard_bytes - result.archive_bytes
                    log.log(
                        logging.WARNING if remaining >= STANDARD_LIMIT else logging.INFO,
                        "COS standard quota checked: last_upload_utc=%s before_bytes=%s archived_files=%s archived_bytes=%s remaining_bytes=%s",
                        last_upload, result.standard_bytes, result.archive_count, result.archive_bytes, remaining,
                    )
        except (CosException, HTTPException, SQLAlchemyError, RuntimeError) as error:
            if isinstance(error, CosServiceError):
                reason = error.get_error_code()
            elif isinstance(error, (HTTPException, RuntimeError)):
                reason = str(error)
            else:
                reason = type(error).__name__
            log.error("COS standard quota check failed: %s", reason)
        stopping.wait(wait_seconds)
