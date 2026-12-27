"""Private family views. No replicas of user text or URLs in the notification index."""
from datetime import date, timedelta
from typing import Annotated, Literal
from uuid import UUID, uuid4

from dateutil.relativedelta import relativedelta
from fastapi import APIRouter, Body, Depends, HTTPException, Query, Response
from pydantic import BaseModel, Field, StrictBool, StringConstraints, ValidationError
from sqlalchemy import case, func, select, update

from .accounts import load_display_names
from .db import get_db, now
from .models import (ArchiveCheck, Child, Event, EventMedia, FamilyNote, Media, MediaChild,
                     MediaFavorite, MediaFile, MediaVisit, MemoryPreferences, UploadBatch, UploadBatchItem,
                     UploadNotice, User)
from .security import admin, current_user, editor
from .services import media_data, timeline_time
from .visibility import media_family_visibility, media_visibility_option, visible_query


def private_response(response: Response):
    response.headers["Cache-Control"] = "private, no-store"


router = APIRouter(prefix="/api/family", tags=["family"], dependencies=[Depends(private_response)])
Positive = Annotated[int, Field(gt=0, strict=True)]


def register_batch_item(db, media, group):
    """A confirmation has a stable identity, even without a title or after a rename."""
    key = str(group.id) if group else str(uuid4())
    expected = group.size if group else 1
    batch = db.get(UploadBatch, key, with_for_update=True)
    if batch is None:
        batch = UploadBatch(id=key, owner_id=media.owner_id, expected=expected)
        db.add(batch)
        db.flush()
    elif batch.owner_id != media.owner_id or batch.expected != expected or batch.closed_at:
        raise HTTPException(409, "本次上传已结束或批次信息不匹配")
    db.add(UploadBatchItem(batch_id=key, media_id=media.id))
    return batch


def publish_batch(db, batch):
    """The batch row is locked. Insert per-photo read state only once, at close."""
    if batch.closed_at:
        return
    batch.closed_at = now()
    # Current locking reads see completions committed while waiting for the batch lock.
    media = db.execute(
        select(Media.id, media_family_visibility())
        .join(UploadBatchItem, UploadBatchItem.media_id == Media.id)
        .where(UploadBatchItem.batch_id == batch.id, Media.owner_id == batch.owner_id,
               Media.purpose == "memory", Media.status == "active")
        .order_by(Media.id).with_for_update()
    ).all()
    recipients = db.execute(select(User.id, User.role).where(
        User.active.is_(True), User.id != batch.owner_id).order_by(User.id)).all()
    notices = [
        UploadNotice(user_id=uid, media_id=mid, created_at=batch.closed_at)
        for uid, role in recipients for mid, visible in media if visible or role == "admin"
    ]
    db.add_all(notices)
    from .web_push import enqueue
    enqueue(db, notices)


def notify_family(db, media):
    """Called once when the last resource of a logical media item becomes active."""
    if media.purpose != "memory":
        return
    member = db.get(UploadBatchItem, media.id)
    if member is None:
        # A standalone upload (including an already in-flight task) is one batch.
        batch = register_batch_item(db, media, None)
        db.flush()
    else:
        batch = db.get(UploadBatch, member.batch_id, with_for_update=True)
    if batch.closed_at:
        return
    batch.completed += 1
    if batch.completed >= batch.expected:
        publish_batch(db, batch)


class FinishBatch(BaseModel):
    completed: int = Field(ge=1, le=1_000_000, strict=True)


@router.post("/upload-batches/{batch_id}/finish")
def finish_batch(batch_id: UUID, data: FinishBatch, db=Depends(get_db), user=Depends(editor)):
    # Duplicates, cancelled selections and paired Live Photo resources may never
    # produce a media record. A settled queue can close this smaller set explicitly.
    batch = db.get(UploadBatch, str(batch_id), with_for_update=True)
    if not batch or batch.owner_id != user.id:
        raise HTTPException(404, "找不到本次上传")
    if not batch.closed_at:
        if batch.completed < data.completed:
            raise HTTPException(409, "本批影像尚未完成校验")
        publish_batch(db, batch)
    db.commit()
    return {"ok": True}


def active(query, user):
    return visible_query(query.where(Media.status == "active", Media.purpose == "memory"), Media, user)


def inbox(user):
    return active(select(UploadNotice).join(Media, UploadNotice.media_id == Media.id).where(
        UploadNotice.user_id == user.id, Media.owner_id != user.id), user)


def summary(db, user):
    query = inbox(user).where(UploadNotice.read_at.is_(None))
    count, latest = db.execute(query.with_only_columns(func.count(UploadNotice.id), func.max(UploadNotice.id))).one()
    return {"unread": count, "latest_id": latest or 0}


def upload_display_names(db, owner_ids):
    """Use a family title only for an unambiguous relationship and child."""
    if not owner_ids:
        return {}
    accounts = db.execute(
        select(User.id, User.nickname, User.username, Child.relationship, Child.nickname, Child.name)
        .outerjoin(Child, (Child.id == User.family_profile_id) & (Child.status == "active"))
        .where(User.id.in_(owner_ids))
    ).all()
    names = {}
    titles = {}
    for uid, nickname, username, relationship, profile_nickname, profile_name in accounts:
        names[uid] = nickname or username
        title = nickname or relationship or profile_nickname or profile_name or username
        if title in {"爸爸", "妈妈", "爷爷", "奶奶", "外公", "外婆"}:
            titles[uid] = title
    if titles:
        children = db.execute(
            select(Child.nickname, Child.name).where(
                Child.status == "active",
                (Child.profile_type == "child") |
                ((Child.profile_type == "person") & (Child.relationship == "孩子")),
            ).limit(2)
        ).all()
        if len(children) == 1:
            nickname, name = children[0]
            for uid, title in titles.items():
                names[uid] = f"{nickname or name}的{title}"
    return names


def batch_summaries(db, user, after, limit=20, batch_id=None):
    """Count all visible originals, including those outside the current inbox page."""
    group = UploadBatchItem.batch_id
    # The cursor belongs to the original delivery, independent of later visibility
    # and individual read changes. Restrict polling to new receipts using the inbox index.
    receipts = (
        select(group, func.max(UploadNotice.id).label("last_id"))
        .select_from(UploadNotice).join(UploadBatchItem, UploadBatchItem.media_id == UploadNotice.media_id)
        .where(UploadNotice.user_id == user.id, UploadNotice.id > after)
        .group_by(group)
    )
    if batch_id is not None:
        receipts = receipts.where(group == str(batch_id))
    receipts = receipts.subquery()
    last = receipts.c.last_id
    query = (
        inbox(user).join(UploadBatchItem, UploadBatchItem.media_id == Media.id)
        .join(receipts, receipts.c.batch_id == group)
        .with_only_columns(
            group, last, Media.owner_id, func.count(),
            func.sum(case((Media.media_type == "video", 1), else_=0)),
        )
        .group_by(group, last, Media.owner_id)
        .order_by(last).limit(limit)
    )
    if batch_id is None:
        query = query.having(func.count(case((UploadNotice.read_at.is_(None), 1))) > 0)
    rows = db.execute(query).all()
    names = upload_display_names(db, {row.owner_id for row in rows})
    return [
        {"batch_id": key, "last_id": last_id, "uploader": names[owner_id],
         "photos": total - int(videos), "videos": int(videos)}
        for key, last_id, owner_id, total, videos in rows
    ]


@router.get("/updates/summary")
def unread(after: int | None = Query(None, ge=0), db=Depends(get_db), user=Depends(current_user)):
    result = summary(db, user)
    if after is not None:
        result["batches"] = batch_summaries(db, user, after)
    return result


def selected_items(db, user, ids):
    if not ids:
        return []
    favorites = select(MediaFavorite.media_id).where(MediaFavorite.user_id == user.id)
    statement = active(select(Media, Media.id.in_(favorites)).where(Media.id.in_(ids)), user)
    rows = db.execute(statement.options(media_visibility_option())).all()
    load_display_names(db, [m for m, _ in rows])
    found = {media.id: dict(media_data(media), kind="media", is_favorite=bool(liked)) for media, liked in rows}
    return [found[mid] for mid in dict.fromkeys(ids) if mid in found]


class Selection(BaseModel):
    ids: list[Positive] = Field(min_length=1, max_length=200)


@router.post("/selection")
def selection(data: Selection, db=Depends(get_db), user=Depends(current_user)):
    items = selected_items(db, user, data.ids)
    visits = dict(db.execute(select(MediaVisit.media_id, MediaVisit.visit_count).where(
        MediaVisit.media_id.in_([item["id"] for item in items]))).all())
    for item in items:
        item["visit_count"] = visits.get(item["id"], 0)
    return {"items": items}


@router.get("/updates")
def updates(before: int | None = Query(None, ge=1), unread_only: bool = False,
            batch_id: UUID | None = None, limit: int = Query(40, ge=1, le=100),
            db=Depends(get_db), user=Depends(current_user)):
    query = inbox(user).outerjoin(UploadBatchItem, UploadBatchItem.media_id == Media.id).add_columns(UploadBatchItem.batch_id)
    if batch_id is not None:
        query = query.where(UploadBatchItem.batch_id == str(batch_id))
    if before is not None:
        query = query.where(UploadNotice.id < before)
    if unread_only:
        query = query.where(UploadNotice.read_at.is_(None))
    rows = db.execute(query.order_by(UploadNotice.id.desc()).limit(limit + 1)).all()
    notices = {row.media_id: (row, key) for row, key in rows[:limit]}
    items = selected_items(db, user, list(notices))
    result = dict(summary(db, user), items=items, next_cursor=rows[limit-1][0].id if len(rows) > limit else None)
    if batch_id is not None:
        batches = batch_summaries(db, user, 0, batch_id=batch_id)
        result["batch"] = batches[0] if batches else None
        names = {item["owner_id"]: batches[0]["uploader"] for item in items} if batches else {}
    else:
        names = upload_display_names(db, {item["owner_id"] for item in items})
    # The heading describes the whole visible batch, independent of pagination and read state.
    keys = {key for _, key in notices.values() if key is not None}
    totals = {}
    if batch_id is not None and result["batch"]:
        totals[str(batch_id)] = result["batch"]["photos"] + result["batch"]["videos"]
    elif keys:
        group = UploadBatchItem.batch_id
        totals = dict(db.execute(
            inbox(user).join(UploadBatchItem, UploadBatchItem.media_id == Media.id)
            .where(group.in_(keys)).with_only_columns(group, func.count()).group_by(group)
        ).all())
    for item in items:
        notice, key = notices[item["id"]]
        item["owner_name"] = names.get(item["owner_id"], item.get("owner_name"))
        item.update(notice_id=notice.id, unread=notice.read_at is None, uploaded_at=notice.created_at,
                    upload_batch_id=key, upload_batch_total=totals.get(key))
    return result


@router.post("/updates/read")
def mark_read(data: Selection, db=Depends(get_db), user=Depends(current_user)):
    # Acknowledge only entries returned to this account. Never use a timestamp watermark:
    # concurrent commits can have the same timestamp or arrive in a different order.
    allowed = db.scalars(inbox(user).with_only_columns(UploadNotice.id)
                         .where(UploadNotice.id.in_(data.ids), UploadNotice.read_at.is_(None))).all()
    if allowed:
        db.execute(update(UploadNotice).where(UploadNotice.user_id == user.id,
                   UploadNotice.id.in_(allowed), UploadNotice.read_at.is_(None)).values(read_at=now()))
    db.commit()
    return summary(db, user)


Month = Annotated[str, StringConstraints(pattern=r"^[0-9]{4}-(0[1-9]|1[0-2])$")]


class Preferences(BaseModel):
    enabled: bool = True
    hidden_media: list[Positive] = Field(default_factory=list, max_length=2000)
    hidden_profiles: list[Positive] = Field(default_factory=list, max_length=500)
    hidden_days: list[date] = Field(default_factory=list, max_length=2000)
    covers: dict[Month, Positive] = Field(default_factory=dict, max_length=1200)


def preferences(db, user):
    stored = db.get(MemoryPreferences, user.id)
    return Preferences.model_validate(stored.settings) if stored else Preferences()


@router.get("/preferences")
def read_preferences(db=Depends(get_db), user=Depends(current_user)):
    return preferences(db, user)


class RecallToggle(BaseModel, extra="forbid"):
    kind: Literal["enabled"]
    value: StrictBool


class RecallIds(BaseModel, extra="forbid"):
    kind: Literal["hidden_media", "hidden_profiles"]
    hidden: StrictBool
    values: list[Positive] = Field(min_length=1, max_length=2000)


class RecallDays(BaseModel, extra="forbid"):
    kind: Literal["hidden_days"]
    hidden: StrictBool
    values: list[date] = Field(min_length=1, max_length=2000)


class RecallCover(BaseModel, extra="forbid"):
    kind: Literal["cover"]
    month: Month
    media_id: Positive
    previous_id: Positive | None


@router.patch("/preferences")
def write_preferences(
    data: Annotated[RecallToggle | RecallIds | RecallDays | RecallCover, Body(discriminator="kind")],
    db=Depends(get_db), user=Depends(current_user),
):
    # Lock the account even on the first write when no preferences row exists yet.
    db.execute(select(User.id).where(User.id == user.id).with_for_update()).one()
    row = db.get(MemoryPreferences, user.id, with_for_update=True, populate_existing=True)
    prefs = Preferences.model_validate(row.settings) if row else Preferences()
    if isinstance(data, RecallToggle):
        prefs.enabled = data.value
    elif isinstance(data, RecallCover):
        current = prefs.covers.get(data.month)
        if current not in (data.previous_id, data.media_id):
            raise HTTPException(409, "该月封面已在其他设备更改，请刷新后重选")
        prefs.covers[data.month] = data.media_id
    else:
        values = getattr(prefs, data.kind)
        if data.hidden:
            values[:] = list(dict.fromkeys([*values, *data.values]))
        else:
            removing = set(data.values)
            values[:] = [value for value in values if value not in removing]
    try:
        updated = Preferences.model_validate(prefs.model_dump())
    except ValidationError:
        raise HTTPException(422, "回顾偏好已达上限，请先移除部分设置") from None
    payload = updated.model_dump(mode="json")
    if row is None:
        db.add(MemoryPreferences(user_id=user.id, settings=payload))
    else:
        row.settings = payload
    db.commit()
    return updated


def candidate_query(user, prefs):
    liked = select(MediaFavorite.media_id).where(MediaFavorite.user_id == user.id)
    diaries = visible_query(select(Event.cover_media_id).where(Event.status == "active",
                            Event.cover_media_id.is_not(None)), Event, user)
    stamp = timeline_time()
    query = active(select(Media.id, stamp.label("stamp")), user)
    if prefs.hidden_profiles:
        query = query.where(Media.id.not_in(select(MediaChild.media_id).where(
            MediaChild.child_id.in_(prefs.hidden_profiles))))
    if prefs.hidden_days:
        query = query.where(func.date(stamp).not_in(prefs.hidden_days))
    if prefs.hidden_media:
        query = query.where(Media.id.not_in(prefs.hidden_media))
    return query.order_by(Media.id.in_(liked).desc(), Media.id.in_(diaries).desc(), stamp.desc(), Media.id.desc())


@router.get("/memories")
def memories(today: date, year: int | None = Query(None, ge=1000, le=9998),
             month: int | None = Query(None, ge=1, le=12), offset: int = Query(0, ge=0), db=Depends(get_db), user=Depends(current_user)):
    prefs = preferences(db, user)
    if not 1001 <= today.year <= 9998 or (month and not year):
        raise HTTPException(422, "日期范围无效")
    if not year and not prefs.enabled:
        return {"items": [], "enabled": False}
    query = candidate_query(user, prefs)
    stamp = timeline_time()
    choices = []
    next_offset = None
    if year:
        for m in ([month] if month else range(1, 13)):
            start = date(year, m, 1)
            window = query.where(stamp >= start, stamp < start + relativedelta(months=1))
            if month:
                rows = db.execute(window.offset(offset).limit(41)).all()
                choices.extend(rows[:40])
                next_offset = offset + 40 if len(rows) > 40 else None
                break
            chosen = prefs.covers.get(start.strftime("%Y-%m"))
            row = db.execute(window.where(Media.id == chosen).limit(1)).first() if chosen else None
            row = row or db.execute(window.limit(1)).first()
            if row:
                choices.append(row)
    else:
        # One query for all anniversaries, one representative per anniversary.
        days = {}
        for y in range(today.year - 1, max(1000, today.year - 101), -1):
            center = today + relativedelta(years=y - today.year)
            for offset in range(-3, 4):
                days[center + timedelta(days=offset)] = y
        # Compare month/day once, including the year boundary and leap-day fallback.
        keys = {d.strftime("%m-%d") for d in days}
        rows = db.execute(query.where(func.date_format(stamp, "%m-%d").in_(keys), stamp < today))
        picked = {}
        for row in rows:
            anniversary = days.get(row.stamp.date())
            if anniversary:
                picked.setdefault(anniversary, row)
        choices = [picked[y] for y in sorted(picked, reverse=True)[:12]]
    ids = [row.id for row in choices]
    items = selected_items(db, user, ids)
    linked = visible_query(select(EventMedia.media_id, Event.id, Event.title, Event.content)
        .join(Event, EventMedia.event_id == Event.id)
        .where(Event.status == "active", EventMedia.media_id.in_(ids)), Event, user)
    diaries = {}
    for mid, eid, title, body in db.execute(linked.order_by(Event.start_at.desc(), Event.id.desc())):
        diaries.setdefault(mid, {"diary_id": eid, "diary_title": title, "diary_excerpt": body[:160]})
    for item in items:
        item.update(diaries.get(item["id"], {}))
    return {"items": items, "enabled": prefs.enabled, "next_offset": next_offset}


def require_memory(db, user, mid):
    if not db.scalar(active(select(Media.id).where(Media.id == mid), user)):
        raise HTTPException(404, "影像不可用")


class Note(BaseModel):
    text: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=500)]


@router.get("/media/{mid}/notes")
def notes(mid: int, before: int | None = Query(None, ge=1), db=Depends(get_db), user=Depends(current_user)):
    require_memory(db, user, mid)
    query = select(FamilyNote, User).join(User, FamilyNote.user_id == User.id).where(FamilyNote.media_id == mid)
    if before:
        query = query.where(FamilyNote.id < before)
    rows = db.execute(query.order_by(FamilyNote.id.desc()).limit(41)).all()
    return {"items": [dict(id=n.id, author=u.display_name, text=n.text, created_at=n.created_at,
                           can_edit=n.user_id == user.id or user.role == "admin") for n, u in rows[:40]],
            "next_cursor": rows[39][0].id if len(rows) > 40 else None}


@router.post("/media/{mid}/notes")
def add_note(mid: int, data: Note, db=Depends(get_db), user=Depends(editor)):
    require_memory(db, user, mid)
    row = FamilyNote(user_id=user.id, media_id=mid, text=data.text)
    db.add(row)
    db.commit()
    return {"id": row.id}


@router.put("/media/{mid}/notes/{nid}")
def edit_note(mid: int, nid: int, data: Note, db=Depends(get_db), user=Depends(editor)):
    require_memory(db, user, mid)
    row = db.get(FamilyNote, nid)
    if not row or row.media_id != mid or (row.user_id != user.id and user.role != "admin"):
        raise HTTPException(404, "记录不存在")
    row.text = data.text
    db.commit()
    return {"id": row.id}


@router.get("/health")
def archive_health(db=Depends(get_db), user=Depends(admin)):
    files = db.execute(select(MediaFile.upload_status, func.count(MediaFile.id),
                        func.sum(MediaFile.file_size)).group_by(MediaFile.upload_status)).all()
    return dict(complete=sum(n for state, n, _ in files if state == "complete"),
                pending=sum(n for state, n, _ in files if state != "complete"),
                bytes=sum(int(size) for state, _, size in files if state == "complete"),
                checks={row.kind: {"at": row.checked_at, "count": row.file_count}
                        for row in db.scalars(select(ArchiveCheck))})
