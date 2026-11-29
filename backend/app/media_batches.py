from datetime import date
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, ConfigDict, StringConstraints
from sqlalchemy import case, func, select
from sqlalchemy.dialects.mysql import insert
from sqlalchemy.orm import lazyload

from .db import get_db
from .models import Media, MediaBatchSetting
from .security import admin, current_user
from .services import set_archive_date, timeline_time
from .shares import shareable_batch_media
from .visibility import visible_query

router = APIRouter(prefix="/api/media-batches")
BatchName = Annotated[str, Query(min_length=1, max_length=255)]


def named_media():
    return (Media.status == "active", Media.purpose == "memory", Media.batch_name != "")


def batch_summaries(user, *filters):
    day = func.date(timeline_time())
    groups = visible_query(select(
        Media.batch_name.label("name"),
        func.sum(case((Media.media_type.in_(("photo", "live_photo")), 1), else_=0)).label("photo_count"),
        func.sum(case((Media.media_type == "video", 1), else_=0)).label("video_count"),
        func.min(day).label("first_archive_date"),
        func.max(day).label("last_archive_date"),
        (func.count() - func.count(day)).label("undated_count"),
        func.max(Media.created_at).label("last_uploaded_at"),
    ).where(*named_media(), *filters), Media, user).group_by(Media.batch_name).subquery()
    return select(
        groups,
        func.coalesce(MediaBatchSetting.hidden, False).label("hidden"),
        func.coalesce(MediaBatchSetting.share_allowed, True).label("share_allowed"),
        func.coalesce(MediaBatchSetting.note, "").label("note"),
    ).outerjoin(MediaBatchSetting, MediaBatchSetting.name == groups.c.name)


@router.get("")
def list_batches(
    q: str = Query(default="", max_length=255),
    visibility: Literal["all", "visible", "hidden"] = "all",
    page: int = Query(default=1, ge=1, le=1000000),
    page_size: int = Query(default=30, ge=1, le=100),
    db=Depends(get_db), user=Depends(current_user),
):
    q = q.strip()
    query = batch_summaries(user, *([Media.batch_name.contains(q, autoescape=True)] if q else []))
    if visibility != "all":
        query = query.where(func.coalesce(MediaBatchSetting.hidden, False) == (visibility == "hidden"))
    total = db.scalar(select(func.count()).select_from(query.subquery()))
    columns = query.selected_columns
    rows = db.execute(query.order_by(columns.last_archive_date.desc(), columns.name)
                      .offset((page - 1) * page_size).limit(page_size)).mappings()
    return {"items": [dict(row) for row in rows], "total": total, "page": page, "page_size": page_size}


@router.get("/detail")
def batch_detail(name: BatchName, db=Depends(get_db), user=Depends(current_user)):
    row = db.execute(batch_summaries(user, Media.batch_name == name)).mappings().one_or_none()
    if row is None:
        raise HTTPException(404, "批次不存在")
    shareable_count = 0
    if user.role in ("admin", "member"):
        owner_scope_id = None if user.role == "admin" else user.id
        eligible = shareable_batch_media(name, owner_scope_id).with_only_columns(Media.id)
        shareable_count = db.scalar(select(func.count()).select_from(eligible.subquery()))
    return {**row, "shareable_count": shareable_count}


class BatchSettingsPatch(BaseModel):
    model_config = ConfigDict(extra="forbid")
    hidden: bool = False
    share_allowed: bool = True
    note: Annotated[str, StringConstraints(strip_whitespace=True, max_length=500)] = ""
    timeline_date: date | None = None


@router.patch("/settings")
def update_batch_settings(name: BatchName, data: BatchSettingsPatch, db=Depends(get_db), user=Depends(admin)):
    changes = data.model_dump(exclude_unset=True)
    if not changes:
        raise HTTPException(422, "请选择需要修改的批次设置")
    filters = (*named_media(), Media.batch_name == name)
    canonical_name = db.scalar(select(Media.batch_name).where(*filters).order_by(Media.id).limit(1))
    if canonical_name is None:
        raise HTTPException(404, "批次不存在")

    batch_fields = ("hidden", "share_allowed", "note")
    if changes.keys() & set(batch_fields):
        # The unique key serializes concurrent edits while preserving fields omitted by the caller.
        stmt = insert(MediaBatchSetting).values(name=canonical_name)
        db.execute(stmt.on_duplicate_key_update(name=MediaBatchSetting.name))
        setting = db.scalar(select(MediaBatchSetting).where(MediaBatchSetting.name == name).with_for_update())
        for field in batch_fields:
            if field in changes:
                setattr(setting, field, changes[field])

    if "timeline_date" in changes:
        rows = db.scalars(select(Media).options(lazyload("*")).where(*filters)
                          .order_by(Media.id).with_for_update()).all()
        for media in rows:
            if media.timeline_date != data.timeline_date:
                set_archive_date(db, media, data.timeline_date)
    db.commit()
    return {"ok": True}
