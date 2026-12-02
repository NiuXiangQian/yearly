import hashlib
import json
import math
import shutil
from datetime import timedelta, timezone
from pathlib import Path, PurePath
from tempfile import NamedTemporaryFile
from typing import Literal
from uuid import UUID, uuid4
from fastapi import APIRouter, Depends, HTTPException, Query, Header, Request, Response
from sqlalchemy import select
from starlette.concurrency import run_in_threadpool
from .db import get_db, now
from .models import Media, MediaFile, MediaMetadata, UploadTask, User
from .schemas import UploadIn
from .security import editor
from .accounts import require_editable, can_edit
from .services import pin_manual_people, require_row, set_children, apply_time, validate_children
from .models import MediaChild
from .storage import get_storage, get_transfer_storage, verify_object
from .cos_storage import COS_MIN_PART_SIZE, COS_PREFIX
from .config import settings
from .media_transfer import DISK_RESERVE, transfer_url, upload_directory, verify_transfer
from .upload_relay import persist_part, relay_directory, staged_parts
from .visibility import visible_query

router = APIRouter(prefix="/api/uploads", tags=["uploads"])
UPLOAD_PARTS_PATH = "/api/upload-parts"
parts_router = APIRouter(prefix=UPLOAD_PARTS_PATH, tags=["uploads"])
EXTENSIONS = {
    "jpg",
    "jpeg",
    "png",
    "heic",
    "heif",
    "webp",
    "dng",
    "cr2",
    "cr3",
    "nef",
    "arw",
    "orf",
    "rw2",
    "raf",
    "mp4",
    "mov",
}
VIDEO = {"mp4", "mov"}


def task_data(task, file):
    return {
        "id": task.id,
        "media_id": task.media_id,
        "file_id": file.id,
        "filename": file.original_filename,
        "sha256": file.sha256,
        "file_size": file.file_size,
        "file_role": file.file_role,
        "status": task.status,
        "part_size": task.part_size,
        "expires_at": task.expires_at,
    }


def owned_task(db, tid, user):
    task = require_row(db, UploadTask, tid)
    if task.owner_id != user.id and user.role != "admin":
        raise HTTPException(403, "只能管理自己的上传任务")
    if task.expires_at < now() and task.status != "complete":
        raise HTTPException(410, "上传任务已过期")
    return task, require_row(db, MediaFile, task.file_id)


@router.post("")
@router.post("/with-permissions")
def create_upload(
    data: UploadIn,
    idempotency_key: str | None = Header(default=None, max_length=36),
    db=Depends(get_db),
    user=Depends(editor),
    storage=Depends(get_storage),
):
    cfg = settings()
    permission_fields = {"share_allowed", "link_share_allowed"}
    permissions = data.model_dump(include=permission_fields, exclude_none=True)
    # All upload creators share a short DB-only critical section. A per-owner lock
    # cannot prevent two family members reserving the same originals concurrently.
    # Use an existing stable row; no MySQL-8 feature or schema migration is needed.
    db.scalar(select(User.id).order_by(User.id).limit(1).with_for_update())
    # Opt-in for durable native clients. Existing browser requests keep their behavior.
    # The shared creation lock also serializes first-use receipts without a JSON unique index.
    # The receipt lives in existing metadata and refers to the same stored tasks on retry.
    receipt = None
    if idempotency_key is not None:
        try:
            key = str(UUID(idempotency_key))
        except ValueError:
            raise HTTPException(422, "Idempotency-Key 必须为 UUID")
        # Omitted permissions retain the fingerprint of uploads already queued before these fields existed.
        fingerprint = hashlib.sha256(
            json.dumps(
                {**data.model_dump(mode="json", exclude=permission_fields), **permissions},
                sort_keys=True,
                separators=(",", ":"),
                ensure_ascii=False,
            ).encode()
        ).hexdigest()
        previous = db.scalar(
            select(MediaMetadata)
            .join(Media, Media.id == MediaMetadata.media_id)
            .where(
                Media.owner_id == user.id,
                MediaMetadata.raw_metadata["_upload_receipt"]["key"].as_string()
                == key,
            )
            .with_for_update()
        )
        if previous:
            if previous.raw_metadata["_upload_receipt"]["fingerprint"] != fingerprint:
                raise HTTPException(409, "同一上传请求不能更换文件、归档信息或权限")
            media = db.scalar(select(Media).where(Media.id == previous.media_id).with_for_update())
            if media.status not in ("uploading", "active"):
                raise HTTPException(409, "原上传媒体已不可用")
            tasks = db.scalars(
                select(UploadTask)
                .where(UploadTask.media_id == media.id)
                .order_by(UploadTask.file_id)
                .with_for_update()
            ).all()
            if any(t.status != "complete" and t.expires_at < now() for t in tasks):
                raise HTTPException(410, "上传任务已过期")
            return {
                "media_id": media.id,
                "timeline_day": media.timeline_date
                or (media.taken_at_local.date() if media.taken_at_local else None),
                "tasks": [task_data(t, db.scalar(select(MediaFile).where(
                    MediaFile.id == t.file_id
                ).with_for_update())) for t in tasks],
            }
        receipt = {"key": key, "fingerprint": fingerprint}
    # This internal namespace cannot be supplied by clients, even without the header.
    data.metadata.pop("_upload_receipt", None)
    if data.folder_id:
        from .folders import active_folder

        folder = require_editable(user, active_folder(db, data.folder_id, user))
        if data.timeline_date and data.timeline_date != folder.timeline_date:
            raise HTTPException(422, "文件夹与归档日期不一致")
        data.timeline_date = folder.timeline_date
    validate_children(db, data.child_ids)
    if len(json.dumps(data.metadata, ensure_ascii=False)) > 1024 * 1024:
        raise HTTPException(413, "元数据超过 1 MiB 限制")
    for f in data.files:
        ext = PurePath(f.original_filename).suffix.lower().lstrip(".")
        if ext not in EXTENSIONS or f.file_size > cfg.max_file_size:
            raise HTTPException(422, "格式不受支持或文件超过大小限制")
        if f.file_role == "live_video" and ext != "mov":
            raise HTTPException(422, "Live Photo 动态原件需为 MOV")
        if f.file_role == "original" and (
            (data.media_type == "video") != (ext in VIDEO)
        ):
            raise HTTPException(422, "媒体类型与文件格式不一致")
        if f.file_role == "preview" and ext not in {
            "jpg",
            "jpeg",
            "png",
            "webp",
            "mp4",
        }:
            raise HTTPException(422, "兼容预览格式不受支持")
    # Match the complete original resource set, including both Live Photo resources.
    # Preview files and filenames do not change the identity of an original.
    original = next(f for f in data.files if f.file_role == "original")
    signature = sorted(
        (f.file_role, f.sha256, f.file_size)
        for f in data.files
        if f.file_role != "preview"
    )
    candidates = db.scalars(
        select(Media)
        .join(MediaFile, MediaFile.media_id == Media.id)
        .where(
            Media.status.in_(["active", "uploading"]),
            Media.purpose == data.purpose,
            Media.media_type == data.media_type,
            MediaFile.file_role == "original",
            MediaFile.sha256 == original.sha256,
        )
        .order_by(Media.id)
        .with_for_update()
    ).unique()
    for existing in candidates:
        # Locking reads see commits made while waiting for the creation lock even
        # under MySQL REPEATABLE READ; lazy relationships would use an old snapshot.
        existing_files = db.scalars(select(MediaFile).where(
            MediaFile.media_id == existing.id
        ).with_for_update()).all()
        if (
            sorted(
                (f.file_role, f.sha256, f.file_size)
                for f in existing_files
                if f.file_role != "preview"
            )
            != signature
        ):
            continue
        if user.role != "admin" and db.scalar(visible_query(
            select(Media.id).where(Media.id == existing.id), Media, user,
        ).with_for_update()) is None:
            raise HTTPException(409, "相同原件已有记录，无法重复创建")
        if existing.status == "uploading":
            tasks = db.scalars(select(UploadTask).where(
                UploadTask.media_id == existing.id,
                UploadTask.status != "complete",
                UploadTask.expires_at >= now(),
            ).with_for_update()).all()
            if tasks:
                raise HTTPException(409, "相同原件已有未完成上传，请继续原任务，不能重复创建")
            continue
        if any(f.upload_status != "complete" for f in existing_files if f.file_role != "preview"):
            continue
        if any(getattr(existing, name) != value for name, value in permissions.items()):
            raise HTTPException(409, "相同原件已上传，所选权限与已有记录不同")
        if not can_edit(user, existing):
            return {
                "media_id": existing.id,
                "timeline_day": existing.timeline_date or (existing.taken_at_local.date() if existing.taken_at_local else None),
                "tasks": [], "duplicate": True,
                "notice": "相同原件已存在且已锁定，已跳过重复上传",
            }
        pin_manual_people(db, existing.id, data.child_ids)
        existing_child_ids = db.scalars(select(MediaChild.child_id).where(
            MediaChild.media_id == existing.id
        ).with_for_update()).all()
        child_ids = sorted(set(existing_child_ids) | set(data.child_ids))
        set_children(db, existing.id, child_ids, MediaChild)
        db.commit()
        notice = "已存在，已跳过重复上传；保留已有日期和信息"
        if any(f.file_role == "preview" for f in data.files):
            notice += "；此次附带的预览未重新保存"
        return {
            "media_id": existing.id,
            "timeline_day": existing.timeline_date
            or (existing.taken_at_local.date() if existing.taken_at_local else None),
            "tasks": [],
            "duplicate": True,
            "notice": notice,
        }
    created_at = now()
    use_cos = (
        cfg.cos_start_at is not None
        and created_at.replace(tzinfo=timezone.utc) >= cfg.cos_start_at
    )
    prefix = COS_PREFIX if use_cos else ""
    bucket = storage.for_key(prefix).bucket_name
    minimum_part_size = max(cfg.upload_part_size, COS_MIN_PART_SIZE) if use_cos else cfg.upload_part_size
    fields = data.model_dump(exclude={"files", "metadata", "child_ids", "time_source"} | permission_fields)
    media = Media(**fields, **permissions, owner_id=user.id, original_time_source=data.time_source)
    apply_time(media)
    db.add(media)
    db.flush()
    set_children(db, media.id, data.child_ids, MediaChild)
    db.add(
        MediaMetadata(
            media_id=media.id,
            raw_metadata={
                **data.metadata,
                **({"_upload_receipt": receipt} if receipt else {}),
            },
            parser_name="ImageIO + AVFoundation"
            if data.metadata.get("source") == "ios_photokit"
            else "exifr + bounded ISO-BMFF",
            parser_version="1",
            parse_status=data.metadata.get("parse_status", "partial"),
            parse_error=data.metadata.get("parse_error"),
        )
    )
    tasks = []
    for f in data.files:
        ext = PurePath(f.original_filename).suffix.lower()
        mime = {
            "jpg": "image/jpeg",
            "jpeg": "image/jpeg",
            "png": "image/png",
            "webp": "image/webp",
            "heic": "image/heic",
            "heif": "image/heif",
            "mov": "video/quicktime",
            "mp4": "video/mp4",
        }.get(ext.lstrip("."), "application/octet-stream")
        directory = "previews" if f.file_role == "preview" else "originals"
        if data.purpose == "avatar":
            directory = "avatars"
        file = MediaFile(
            **{**f.model_dump(), "mime_type": mime},
            media_id=media.id,
            oss_bucket=bucket,
            oss_object_key=f"{prefix}{directory}/{created_at:%Y/%m}/{uuid4().hex}{ext}",
            created_at=created_at,
        )
        db.add(file)
        db.flush()
        task = UploadTask(
            id=str(uuid4()),
            owner_id=user.id,
            media_id=media.id,
            file_id=file.id,
            part_size=max(minimum_part_size, math.ceil(f.file_size / 9999)),
            expires_at=created_at + timedelta(days=7),
        )
        db.add(task)
        db.flush()
        tasks.append(task_data(task, file))
    # Initiation is lazy, so a failed create never leaves untracked multipart uploads.
    db.commit()
    return {
        "media_id": media.id,
        "timeline_day": media.timeline_date
        or (media.taken_at_local.date() if media.taken_at_local else None),
        "tasks": tasks,
    }


@router.get("")
def list_uploads(db=Depends(get_db), user=Depends(editor)):
    tasks = db.scalars(
        select(UploadTask)
        .where(
            UploadTask.owner_id == user.id,
            UploadTask.status.in_(["pending", "uploading"]),
            UploadTask.expires_at > now(),
        )
        .order_by(UploadTask.created_at.desc())
    )
    return [task_data(t, db.get(MediaFile, t.file_id)) for t in tasks]


@router.get("/{tid}")
def upload_status(
    tid: str, include_staged: bool = False, db=Depends(get_db), user=Depends(editor), storage=Depends(get_storage)
):
    task, file = owned_task(db, tid, user)
    # Read the spool before cloud storage so a part being promoted is visible in at least one list.
    staged = staged_parts(tid) if include_staged and task.status == "uploading" else []
    parts = (
        storage.for_key(file.oss_object_key).parts(file, task.oss_upload_id)
        if task.oss_upload_id and task.status == "uploading"
        else []
    )
    result = {
        **task_data(task, file),
        "parts": [{"number": p.part_number, "size": p.size} for p in parts],
    }
    if include_staged:
        result["staged_parts"] = staged
    return result


@router.post("/{tid}/sign")
def sign_part(
    tid: str,
    number: int = Query(ge=1, le=10000),
    via: Literal["oss", "server"] = "server",
    db=Depends(get_db),
    user=Depends(editor),
    storage=Depends(get_storage),
):
    task, file = owned_task(db, tid, user)
    if task.status not in ("pending", "uploading"):
        raise HTTPException(409, "任务当前不可上传")
    if number > math.ceil(file.file_size / task.part_size):
        raise HTTPException(422, "分片序号超过文件大小")
    # Lock the task while creating its single multipart upload ID.
    task = db.scalar(
        select(UploadTask)
        .where(UploadTask.id == tid)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    if task.status not in ("pending", "uploading"):
        raise HTTPException(409, "任务当前不可上传")
    provider = storage.for_key(file.oss_object_key)
    if not task.oss_upload_id:
        task.oss_upload_id = provider.initiate(file)
        task.status = "uploading"
        db.commit()
    url = (
        transfer_url(f"{UPLOAD_PARTS_PATH}/{tid}/{number}", 900)
        if via == "server" else provider.sign_part(file, task.oss_upload_id, number)
    )
    return {"url": url, "expires_in": 900}


def authorized_part(
    tid: str, number: int, expires: int, signature: str = Query(pattern=r"^[a-f0-9]{64}$"), db=Depends(get_db),
):
    verify_transfer(f"{UPLOAD_PARTS_PATH}/{tid}/{number}", expires, signature)
    task = require_row(db, UploadTask, tid)
    if task.expires_at < now():
        raise HTTPException(410, "上传任务已过期")
    if task.status != "uploading" or not task.oss_upload_id:
        raise HTTPException(409, "任务当前不可上传")
    file = require_row(db, MediaFile, task.file_id)
    expected = min(task.part_size, file.file_size - (number - 1) * task.part_size)
    upload_id = task.oss_upload_id
    db.close()
    return file, upload_id, expected


@parts_router.put("/{tid}/{number}", status_code=204)
async def receive_part(
    tid: str, number: int, request: Request, part=Depends(authorized_part), storage=Depends(get_transfer_storage),
):
    file, upload_id, expected = part
    length = request.headers.get("content-length")
    if length is not None and (not length.isdigit() or int(length) != expected):
        raise HTTPException(422, "分片大小不正确")
    staged = request.headers.get("x-yearly-part-receipt") == "staged"
    keep = file.mime_type.startswith("video/")
    if staged:
        directory = relay_directory(tid)
    else:
        directory = upload_directory(file) if keep else settings().media_transfer_directory / "incoming"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    if shutil.disk_usage(directory).free < expected + DISK_RESERVE:
        raise HTTPException(507, "服务器上传空间不足，请稍后重试")

    # Keep the phone's uplink independent of the cloud connection and its timeouts.
    # Only a complete, size-checked part can be forwarded or retained for previews.
    with NamedTemporaryFile(dir=directory, delete=False) as target:
        temporary = Path(target.name)
        received = 0
        try:
            async for chunk in request.stream():
                received += len(chunk)
                if received > expected:
                    raise HTTPException(422, "分片大小不正确")
                if chunk:
                    await run_in_threadpool(target.write, chunk)
            if received != expected:
                raise HTTPException(422, "分片大小不正确")
            if staged:
                await run_in_threadpool(persist_part, target, temporary, number)
                return Response(status_code=202)
            await run_in_threadpool(target.seek, 0)
            provider = storage.for_key(file.oss_object_key)
            await run_in_threadpool(provider.upload_part, file, upload_id, number, target.file)
            if keep:
                temporary.replace(directory / f"{number}.part")
        finally:
            temporary.unlink(missing_ok=True)
    return Response(status_code=204)


@router.post("/{tid}/complete")
def complete_upload(
    tid: str, db=Depends(get_db), user=Depends(editor), storage=Depends(get_storage)
):
    task, file = owned_task(db, tid, user)
    db.scalar(select(Media).where(Media.id == task.media_id).with_for_update())
    task = db.scalar(
        select(UploadTask)
        .where(UploadTask.id == tid)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    if task.status == "complete":
        return {"status": "complete", "media_id": task.media_id}
    if task.status != "uploading":
        raise HTTPException(409, "请先上传文件分片")
    # HEAD recovers a completion whose cloud response or following DB commit was interrupted.
    provider = storage.for_key(file.oss_object_key)
    info = provider.head(file)
    if info is None:
        parts = provider.parts(file, task.oss_upload_id)
        count = math.ceil(file.file_size / task.part_size)
        if [p.part_number for p in parts] != list(range(1, count + 1)):
            missing = set(range(1, count + 1)).difference(p.part_number for p in parts)
            if missing and missing.issubset(p["number"] for p in staged_parts(tid)):
                raise HTTPException(503, "服务器已接收分片，正在转存到对象存储", headers={"Retry-After": "15"})
            raise HTTPException(409, "分片不完整")
        for p in parts:
            expected = min(
                task.part_size, file.file_size - (p.part_number - 1) * task.part_size
            )
            if p.size != expected:
                raise HTTPException(409, "分片大小不正确")
        provider.complete(file, task.oss_upload_id, parts)
        info = provider.head(file)
    verify_object(file, info)
    file.upload_status = "complete"
    task.status = "complete"
    task.updated_at = now()
    db.flush()
    remaining = db.scalar(
        select(UploadTask.id)
        .where(UploadTask.media_id == task.media_id, UploadTask.status != "complete")
        .limit(1)
        .with_for_update()
    )
    media = db.get(Media, task.media_id)
    if not remaining and media.status == "uploading":
        media.status = "active"
    db.commit()
    return {"status": "complete", "media_id": task.media_id}
