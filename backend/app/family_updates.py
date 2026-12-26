"""Private family views. No replicas of user text or URLs in the notification index."""
from datetime import date, timedelta
from typing import Annotated

from dateutil.relativedelta import relativedelta
from fastapi import APIRouter, Depends, HTTPException, Query, Response
from pydantic import BaseModel, Field, StringConstraints
from sqlalchemy import func, select, update
from sqlalchemy.dialects.mysql import insert

from .accounts import load_display_names
from .db import get_db, now
from .models import (ArchiveCheck, Event, EventMedia, FamilyNote, Media, MediaChild,
                     MediaFavorite, MediaFile, MediaVisit, MemoryPreferences, UploadNotice, User)
from .security import admin, current_user, editor
from .services import media_data, timeline_time
from .visibility import media_family_visibility, media_visibility_option, visible_query


def private_response(response: Response):
    response.headers["Cache-Control"] = "private, no-store"


router = APIRouter(prefix="/api/family", tags=["family"], dependencies=[Depends(private_response)])
Positive = Annotated[int, Field(gt=0, strict=True)]


def notify_family(db, media):
    """Called in the uploading -> active transaction, while holding the media lock."""
    if media.purpose != "memory":
        return
    recipients = select(User.id).where(User.active.is_(True), User.id != media.owner_id)
    if not db.scalar(select(Media.id).where(Media.id == media.id, media_family_visibility())):
        recipients = recipients.where(User.role == "admin")
    from .web_push import enqueue

    notices = [UploadNotice(user_id=uid, media_id=media.id) for uid in db.scalars(recipients.order_by(User.id))]
    db.add_all(notices)
    enqueue(db, notices)


def active(query, user):
    return visible_query(query.where(Media.status == "active", Media.purpose == "memory"), Media, user)


def inbox(user):
    return active(select(UploadNotice).join(Media, UploadNotice.media_id == Media.id).where(
        UploadNotice.user_id == user.id, Media.owner_id != user.id), user)


def summary(db, user):
    query = inbox(user).where(UploadNotice.read_at.is_(None))
    count, latest = db.execute(query.with_only_columns(func.count(UploadNotice.id), func.max(UploadNotice.id))).one()
    return {"unread": count, "latest_id": latest or 0}


@router.get("/updates/summary")
def unread(db=Depends(get_db), user=Depends(current_user)):
    return summary(db, user)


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
            limit: int = Query(40, ge=1, le=100), db=Depends(get_db), user=Depends(current_user)):
    query = inbox(user)
    if before is not None:
        query = query.where(UploadNotice.id < before)
    if unread_only:
        query = query.where(UploadNotice.read_at.is_(None))
    rows = db.scalars(query.order_by(UploadNotice.id.desc()).limit(limit + 1)).all()
    notices = {row.media_id: row for row in rows[:limit]}
    items = selected_items(db, user, list(notices))
    for item in items:
        notice = notices[item["id"]]
        item.update(notice_id=notice.id, unread=notice.read_at is None, uploaded_at=notice.created_at)
    return dict(summary(db, user), items=items, next_cursor=rows[limit-1].id if len(rows) > limit else None)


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


class Preferences(BaseModel):
    enabled: bool = True
    hidden_media: list[Positive] = Field(default_factory=list, max_length=2000)
    hidden_profiles: list[Positive] = Field(default_factory=list, max_length=500)
    hidden_days: list[date] = Field(default_factory=list, max_length=2000)
    covers: dict[Annotated[str, StringConstraints(pattern=r"^[0-9]{4}-(0[1-9]|1[0-2])$")], Positive] = Field(default_factory=dict, max_length=1200)


def preferences(db, user):
    stored = db.get(MemoryPreferences, user.id)
    return Preferences.model_validate(stored.settings) if stored else Preferences()


@router.get("/preferences")
def read_preferences(db=Depends(get_db), user=Depends(current_user)):
    return preferences(db, user)


@router.put("/preferences")
def write_preferences(data: Preferences, db=Depends(get_db), user=Depends(current_user)):
    payload = data.model_dump(mode="json")
    db.execute(insert(MemoryPreferences).values(user_id=user.id, settings=payload)
               .on_duplicate_key_update(settings=payload))
    db.commit()
    return data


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
