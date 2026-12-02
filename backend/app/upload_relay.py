import filecmp
import fcntl
import logging
import math
import os
import time
from contextlib import suppress
from uuid import UUID

import anyio
from fastapi import HTTPException

from .config import settings
from .db import SessionLocal, now
from .media_transfer import upload_directory
from .models import MediaFile, UploadTask
from .storage import get_transfer_storage

log = logging.getLogger(__name__)
RETRY_SECONDS = 30


def relay_root():
    return settings().media_transfer_directory / "upload-relay"


def relay_directory(task_id):
    return relay_root() / str(UUID(task_id))


def staged_parts(task_id):
    parts = []
    for path in relay_directory(task_id).glob("*.part"):
        with suppress(FileNotFoundError):
            parts.append({"number": int(path.stem), "size": path.stat().st_size})
    return parts


def persist_part(target, temporary, number):
    target.flush()
    os.fsync(target.fileno())
    destination = temporary.with_name(f"{number}.part")
    while True:
        try:
            os.link(temporary, destination)
            break
        except FileExistsError:
            try:
                if filecmp.cmp(temporary, destination, shallow=False):
                    break
            except FileNotFoundError:
                # The worker just moved an acknowledged part out of the spool.
                continue
            raise HTTPException(422, "同一分片已保存了不同内容")
    # Sync the new entry and its ancestors before acknowledging it to the client.
    for directory in (destination.parent, destination.parent.parent, relay_root().parent):
        fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)


def relay_part(path, database=SessionLocal, storage_factory=get_transfer_storage):
    task_id = path.parent.name
    number = int(path.stem)
    with database() as db:
        task = db.get(UploadTask, task_id)
        if not task or task.status != "uploading" or task.expires_at < now() or not task.oss_upload_id:
            path.unlink(missing_ok=True)
            return
        file = db.get(MediaFile, task.file_id)
        expected = min(task.part_size, file.file_size - (number - 1) * task.part_size) if file else 0
        if not file or not 1 <= number <= math.ceil(file.file_size / task.part_size) or path.stat().st_size != expected:
            log.error("Discarding invalid staged upload part")
            path.unlink(missing_ok=True)
            return
        upload_id = task.oss_upload_id
        db.expunge(file)
    with path.open("rb") as source:
        storage_factory().for_key(file.oss_object_key).upload_part(file, upload_id, number, source)
    if file.mime_type.startswith("video/"):
        directory = upload_directory(file)
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        path.replace(directory / path.name)
    else:
        path.unlink(missing_ok=True)


def relay_next():
    root = relay_root()
    if not root.is_dir():
        return False
    # One bounded sender across API processes sharing this storage volume.
    with (root / ".worker.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return False
        ready = []
        for path in root.glob("*/*.part"):
            with suppress(FileNotFoundError):
                due = path.stat().st_mtime
                if due <= time.time():
                    ready.append((due, path))
        if not ready:
            return False
        _, path = min(ready)
        try:
            relay_part(path)
        except FileNotFoundError:
            pass
        except Exception as error:
            log.warning("Staged upload relay failed: %s", type(error).__name__)
            due = time.time() + RETRY_SECONDS
            with suppress(FileNotFoundError):
                os.utime(path, (due, due))
        return True


async def relay_uploads():
    while True:
        try:
            if await anyio.to_thread.run_sync(relay_next, abandon_on_cancel=True):
                continue
        except OSError as error:
            log.warning("Could not scan staged upload parts: %s", type(error).__name__)
        await anyio.sleep(2)
