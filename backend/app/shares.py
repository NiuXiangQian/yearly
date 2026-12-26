"""Public sharing has its own allowlisted payload and never grants original access."""
import hashlib
import hmac
import re
import secrets
from base64 import urlsafe_b64encode
from collections import defaultdict
from datetime import date, timedelta
from html import escape
from typing import Literal, Annotated
from types import SimpleNamespace

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response
from fastapi.responses import HTMLResponse, RedirectResponse
from pydantic import BaseModel, ConfigDict, Field, model_validator
from sqlalchemy import select, func, literal, union_all, or_, case
from sqlalchemy.dialects.mysql import insert

from .age import age_at
from .config import settings
from .db import get_db, now
from .models import (
    TimelineShare,
    MediaFile,
    ShareVisit,
    Media,
    TimelineFolder,
    Event,
    User,
    VideoPreview,
    TimelineDay,
    Child,
    MediaChild,
    EventChild,
)
from .security import editor, admin
from .services import timeline_time, filter_children, increment_media_visit
from .share_card import (
    ShareCardChoice, ShareCardRound, ShareCardRoundToken, card_people,
    card_people_fingerprint, generate_card_options, selected_card_copy,
)
from .share_cover import batch_cover_profiles, group_cover, public_avatar_visibility
from .visibility import sharing_visibility
from .storage import get_storage, preview_resource

router = APIRouter(prefix="/api", tags=["sharing"])


class ShareScope(BaseModel):
    model_config = ConfigDict(extra="forbid")
    title: str = Field(default="", max_length=120)
    start_date: date | None = None
    end_date: date | None = None
    media_ids: list[Annotated[int, Field(gt=0, strict=True)]] | None = Field(default=None, min_length=1, max_length=200)
    batch_name: str | None = Field(default=None, min_length=1, max_length=255)
    profile_ids: list[Annotated[int, Field(gt=0, strict=True)]] = Field(default_factory=list)

    @model_validator(mode="after")
    def validate_scope(self):
        if self.batch_name is not None:
            if not self.batch_name.strip():
                raise ValueError("请选择已命名的批次")
            if any(value is not None for value in (self.start_date, self.end_date, self.media_ids)):
                raise ValueError("批次分享不能同时指定影像或日期范围")
        elif self.media_ids is not None:
            if self.start_date is not None or self.end_date is not None:
                raise ValueError("指定影像分享不能同时设置日期范围")
            self.media_ids = list(dict.fromkeys(self.media_ids))
        elif self.start_date is None or self.end_date is None or self.end_date < self.start_date:
            raise ValueError("请提供有效的起止日期，结束日期不能早于开始日期")
        self.profile_ids = list(dict.fromkeys(self.profile_ids))
        return self


class ShareCreate(ShareScope):
    preview_revision: str | None = Field(default=None, max_length=64)
    hours: int = Field(default=24, ge=1, le=168)
    card_copy: ShareCardChoice | None = None


class ShareCardOptionsRequest(ShareScope):
    previous_round: ShareCardRoundToken | None = None


def share_cover_profiles(db, share, limit=None):
    is_batch = share.batch_name is not None
    if is_batch and not share.profiles:
        media, _ = shared_queries(share)
        return db.scalars(batch_cover_profiles(media).limit(limit)).all()
    profiles = sorted(share.profiles, key=lambda profile: (profile.sort_order, profile.id))
    if not is_batch:
        profiles = [profile for profile in profiles if profile.avatar_media_id][:9]
    return profiles[:limit]


def visible_card_copy(db, share):
    copy = share.card_copy
    if copy is None:
        return None
    media, events = shared_queries(share)
    for ids, query, column in (
        (copy["media_ids"], media, Media.id), (copy["event_ids"], events, Event.id),
    ):
        if ids and set(db.scalars(query.with_only_columns(column).where(column.in_(ids)))) != set(ids):
            return None
    fingerprint = copy.get("people_fingerprint")
    if fingerprint and fingerprint != card_people_fingerprint(card_people(db, copy["media_ids"], share.profile_ids)):
        return None
    return copy


def share_info(db, share):
    profiles = share.profiles
    profile = profiles[0] if len(profiles) == 1 else None
    is_selection = share.media_ids is not None
    is_batch = share.batch_name is not None
    copy = visible_card_copy(db, share)
    title = share.title or (copy["title"] if copy else "")
    if not title and profiles:
        names = "、".join(p.nickname or p.name for p in profiles[:2])
        if len(profiles) > 2:
            names += f"等 {len(profiles)} 位"
        all_children = all(
            p.profile_type == "child" or (p.profile_type == "person" and p.relationship == "孩子")
            for p in profiles
        )
        album = "成长相册" if all_children else "时光相册"
        title = f"{names}的{album}"
    description = (
        "挑了些喜欢的瞬间，想和你分享。"
        if is_selection else "一起看看这批珍藏的回忆。" if is_batch else "一起翻翻这些日子里的回忆。"
    )
    return {
        "id": share.id,
        "scope": "batch" if is_batch else "selection" if is_selection else "date_range",
        "selected_count": len(share.media_ids) if is_selection else None,
        "title": share.title,
        "profile_ids": share.profile_ids,
        "profile_name": (profile.nickname or profile.name) if profile else None,
        "has_avatar": bool(share_cover_profiles(db, share, limit=1)),
        "card_title": title or "我们的家庭相册",
        "card_description": copy["description"] if copy else description,
        "start_date": share.start_date,
        "end_date": share.end_date,
        "expires_at": share.expires_at.isoformat() + "Z",
        "revoked": share.revoked,
        "expired": share.expires_at <= now(),
    }


def share_token(share):
    # Reconstruct current links with a domain-separated server secret. The DB still
    # stores only a hash, and links created with older secrets remain valid.
    identity = f"yearly-share:v1:{share.id}:{share.created_by}:{share.created_at.isoformat()}"
    return urlsafe_b64encode(
        hmac.digest(settings().session_secret.encode(), identity.encode(), "sha256")
    ).decode().rstrip("=")


def token_hash(token):
    return hashlib.sha256(token.encode()).hexdigest()


def share_site():
    config = settings()
    return config.allowed_origin.rstrip("/") + config.app_base_path


def saved_token(share):
    token = share_token(share)
    return token if hmac.compare_digest(token_hash(token), share.token_hash) else None


def managed_share(sid, db, user):
    share = db.get(TimelineShare, sid)
    if not share or (user.role != "admin" and share.created_by != user.id):
        raise HTTPException(404, "分享不存在")
    return share


def preview_rows(db, share, offset):
    root = root_query(share)
    query = select(root).order_by(root.c.day.desc(), root.c.position.desc(),
        root.c.taken.is_(None).asc(), root.c.taken.desc(), root.c.id.desc(), root.c.kind.desc())
    # Cover both membership and edits to the entries reviewed by the sender.
    digest = hashlib.sha256()
    counts = {"media": 0, "event": 0}
    page = []
    for index, row in enumerate(db.execute(query.execution_options(yield_per=500))):
        counts[row.kind] += 1
        digest.update(f"{row.kind}/{row.id}/{row.day}/{row.changed};".encode())
        if offset <= index < offset + 40:
            page.append(row)
    return digest.hexdigest(), counts, page


@router.post("/shares/preview")
def preview_share(data: ShareScope, response: Response, offset: int = Query(0, ge=0),
                  db=Depends(get_db), user=Depends(editor)):
    response.headers["Cache-Control"] = "private, no-store"
    share = prepare_share(data, db, user, user.id if user.role != "admin" else None)
    return share_preview_page(db, share, offset)


def share_preview_page(db, share, offset):
    revision, counts, page = preview_rows(db, share, offset)
    mids = [r.id for r in page if r.kind == "media"]
    eids = [r.id for r in page if r.kind == "event"]
    media = {m.id: m for m in db.execute(select(Media.id, Media.title, Media.media_type, Media.duration_ms)
                                         .where(Media.id.in_(mids)))}
    files = dict(db.execute(select(MediaFile.media_id, MediaFile.id).where(
        MediaFile.media_id.in_(mids), MediaFile.file_role == "original", MediaFile.upload_status == "complete")).all())
    events = {e.id: e for e in db.execute(select(Event.id, Event.title, Event.content).where(Event.id.in_(eids)))}
    ages = public_child_ages(db, mids)
    items = []
    for r in page:
        if r.kind == "media":
            item = public_media(media[r.id], ages.get(r.id))
            # An authenticated thumbnail reference, never a reusable public URL.
            item["thumbnail_file_id"] = files.get(r.id)
        else:
            item = dict(kind="event", id=r.id, title=events[r.id].title, content=events[r.id].content)
        item["day"] = r.day
        items.append(item)
    return {"revision": revision, "items": items, "media_count": counts["media"],
            "event_count": counts["event"], "dynamic": share.media_ids is None,
            "next_offset": offset + 40 if offset + 40 < sum(counts.values()) else None}


def verify_share_preview(db, share, revision):
    if revision is not None and preview_rows(db, share, 0)[0] != revision:
        raise HTTPException(409, "分享内容发生了变化，请重新预览并确认")


@router.post("/shares")
def create_share(data: ShareCreate, response: Response, db=Depends(get_db), user=Depends(editor)):
    share = prepare_share(data, db, user, user.id if user.role != "admin" else None)
    verify_share_preview(db, share, data.preview_revision)
    return save_share(share, data.hours, data.card_copy, response, db)


@router.post("/shares/card-copy-options", response_model=ShareCardRound)
def create_card_options(data: ShareCardOptionsRequest, response: Response, db=Depends(get_db), user=Depends(editor)):
    share = prepare_share(data, db, user, user.id if user.role != "admin" else None)
    return share_card_options(share, data.previous_round, response, db)


def share_card_options(share, previous_round, response, db):
    media, events = shared_queries(share)
    response.headers["Cache-Control"] = "no-store"
    return generate_card_options(db, share, media, events, previous_round)


def prepare_share(data, db, user, owner_scope_id):
    profiles = db.scalars(select(Child).where(
        Child.id.in_(data.profile_ids), Child.status != "deleted",
    ).order_by(Child.id)).all() if data.profile_ids else []
    if len(profiles) != len(data.profile_ids):
        raise HTTPException(422, "关联的人物或宠物不存在")
    if data.media_ids is not None:
        # Validate the same permissions used by all public endpoints. Never silently
        # replace missing/hidden items with a broader date or folder scope.
        selected, _ = shared_queries(SimpleNamespace(media_ids=data.media_ids, owner_scope_id=owner_scope_id))
        visible = set(db.scalars(selected.with_only_columns(Media.id)))
        if visible != set(data.media_ids):
            raise HTTPException(422, "部分影像不存在、已删除或不允许分享，请重新选择")
        if profiles and db.scalar(filter_children(
            selected, MediaChild, Media, data.profile_ids, "any",
        ).with_only_columns(Media.id).limit(1)) is None:
            raise HTTPException(422, "所选影像没有关联任何已勾选的人物")
    elif data.batch_name is not None:
        eligible = shareable_batch_media(data.batch_name, owner_scope_id, data.profile_ids)
        if db.scalar(eligible.with_only_columns(Media.id).limit(1)) is None:
            raise HTTPException(422, "这个批次没有符合条件且允许分享的影像")
    today = now().date()
    return TimelineShare(
        created_by=user.id,
        owner_scope_id=owner_scope_id,
        title=data.title.strip(),
        profiles=profiles,
        media_ids=data.media_ids,
        batch_name=data.batch_name,
        # Selection and batch shares use a single virtual page.
        start_date=data.start_date or today,
        end_date=data.end_date or today,
    )


def save_share(share, hours, card_copy, response, db):
    if card_copy is not None:
        share.card_copy = selected_card_copy(share, card_copy)
        if visible_card_copy(db, share) is None:
            raise HTTPException(409, "可分享内容已经变化，请重新生成文案。")
    share.token_hash = secrets.token_hex(32)
    share.expires_at = now() + timedelta(hours=hours)
    db.add(share)
    db.flush()
    db.refresh(share)
    token = share_token(share)
    share.token_hash = token_hash(token)
    db.commit()
    response.headers["Cache-Control"] = "no-store"
    return {
        **share_info(db, share),
        "batch_name": share.batch_name, "token": token, "link_available": True,
        "can_copy": True, "visit_count": 0, "visitor_count": 0,
    }


@router.get("/shares")
def list_shares(db=Depends(get_db), user=Depends(editor)):
    query = select(TimelineShare)
    if user.role != "admin":
        query = query.where(TimelineShare.created_by == user.id)
    shares = db.scalars(query.order_by(TimelineShare.id.desc()).limit(100)).all()
    counts = {
        row.share_id: {"visit_count": row.visits, "visitor_count": row.visitors}
        for row in db.execute(
            select(
                ShareVisit.share_id,
                func.sum(ShareVisit.visit_count).label("visits"),
                func.count().label("visitors"),
            )
            .where(ShareVisit.share_id.in_([s.id for s in shares]))
            .group_by(ShareVisit.share_id)
        )
    }
    return [
        {
            **share_info(db, s),
            "batch_name": s.batch_name,
            **counts.get(s.id, {"visit_count": 0, "visitor_count": 0}),
            "link_available": saved_token(s) is not None,
            "can_copy": True,
        }
        for s in shares
    ]


@router.get("/shares/{sid}/link")
def read_share_link(sid: int, response: Response, db=Depends(get_db), user=Depends(editor)):
    share = managed_share(sid, db, user)
    if share.revoked or share.expires_at <= now():
        raise HTTPException(404, "分享链接不可用")
    token = saved_token(share)
    if token is None:
        raise HTTPException(409, "此记录无法找回原链接，可按原范围创建新链接")
    response.headers["Cache-Control"] = "no-store"
    return {"token": token}


class ShareCopy(BaseModel):
    preview_revision: str | None = Field(default=None, max_length=64)
    model_config = ConfigDict(extra="forbid")
    hours: int = Field(default=24, ge=1, le=168)
    card_copy: ShareCardChoice | None = None


class ShareCopyOptionsRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    previous_round: ShareCardRoundToken | None = None


@router.post("/shares/{sid}/copy/preview")
def preview_copy(sid: int, response: Response, offset: int = Query(0, ge=0),
                 db=Depends(get_db), user=Depends(editor)):
    response.headers["Cache-Control"] = "private, no-store"
    return share_preview_page(db, prepare_share_copy(sid, db, user), offset)


@router.post("/shares/{sid}/copy")
def copy_share(sid: int, data: ShareCopy, response: Response, db=Depends(get_db), user=Depends(editor)):
    draft = prepare_share_copy(sid, db, user)
    verify_share_preview(db, draft, data.preview_revision)
    return save_share(draft, data.hours, data.card_copy, response, db)


@router.post("/shares/{sid}/copy/card-copy-options", response_model=ShareCardRound)
def copy_card_options(sid: int, data: ShareCopyOptionsRequest, response: Response, db=Depends(get_db), user=Depends(editor)):
    draft = prepare_share_copy(sid, db, user)
    return share_card_options(draft, data.previous_round, response, db)


def prepare_share_copy(sid, db, user):
    share = managed_share(sid, db, user)
    if share.batch_name is not None:
        scope = {"batch_name": share.batch_name}
    elif share.media_ids is not None:
        scope = {"media_ids": share.media_ids}
    else:
        scope = {"start_date": share.start_date, "end_date": share.end_date}
    request = ShareScope(title=share.title, profile_ids=share.profile_ids, **scope)
    return prepare_share(request, db, user, share.owner_scope_id)


@router.delete("/shares/{sid}")
def revoke_share(sid: int, db=Depends(get_db), user=Depends(editor)):
    share = managed_share(sid, db, user)
    share.revoked = True
    db.commit()
    return {"ok": True}


def public_share(token: str, response: Response, db=Depends(get_db)):
    response.headers["X-Robots-Tag"] = "noindex, nofollow, noarchive"
    share = db.scalar(
        select(TimelineShare).where(
            TimelineShare.token_hash == token_hash(token)
        )
    )
    if not share or share.revoked or share.expires_at <= now():
        raise HTTPException(404, "分享已失效或不存在")
    owner = db.get(User, share.created_by)
    if not owner or not owner.active or owner.role not in ("admin", "member"):
        raise HTTPException(404, "分享已失效或不存在")
    if any(profile.status == "deleted" for profile in share.profiles):
        raise HTTPException(404, "分享已失效或不存在")
    if share.batch_name is not None:
        media, _ = shared_queries(share)
        if db.scalar(media.with_only_columns(Media.id).limit(1)) is None:
            raise HTTPException(404, "分享已失效或不存在")
    return share


@router.get("/public/shares/{token}/page", response_class=HTMLResponse)
def share_page(token: str, response: Response, db=Depends(get_db)):
    status = 200
    try:
        info = share_info(db, public_share(token, response, db))
    except HTTPException as error:
        status = error.status_code
        info = {
            "card_title": "分享已失效或不存在",
            "card_description": "请联系分享者获取新的链接",
            "has_avatar": False,
        }
    config = settings()
    base = share_site()
    image = f"{base}/api/public/shares/{token}/avatar" if info["has_avatar"] else f"{base}/share-logo.png"
    title, description, image = (
        escape(value, quote=True)
        for value in (info["card_title"], info["card_description"], image)
    )
    entry = config.app_base_path + "/share-entry.js"
    logo = config.app_base_path + "/yearly-icon.png"
    return HTMLResponse(f'''<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta name="robots" content="noindex, nofollow, noarchive">
  <meta name="referrer" content="no-referrer">
  <meta name="theme-color" content="#f3f5f7">
  <title>{title}</title>
  <meta name="description" content="{description}">
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="yearly">
  <meta property="og:title" content="{title}">
  <meta property="og:description" content="{description}">
  <meta property="og:image" content="{image}">
  <link rel="image_src" href="{image}">
  <link rel="icon" href="{image}">
  <style>
    body:has(.share-cover) {{ margin: 0; background: #f3f5f7; color: #202d3c; }}
    .share-cover {{ box-sizing: border-box; max-width: 1040px; margin: auto; padding: 0 16px; font: 14px/1.6 system-ui, sans-serif; }}
    .share-cover header {{ position: relative; display: grid; place-content: center; min-height: 54px; border-bottom: 1px solid #d6dfe8; font-weight: 650; font-size: 16px; }}
    .share-cover header img {{ position: absolute; left: 0; top: 14px; border-radius: 6px; }}
    .share-cover section {{ padding: 14px 0; border-bottom: 1px solid #d6dfe8; }}
    .share-cover h1 {{ margin: 0 0 3px; font: 650 clamp(21px, 4vw, 27px)/1.25 "Songti SC", Georgia, serif; overflow-wrap: anywhere; }}
    .share-cover p {{ margin: 0; color: #526478; }}
    @media (max-width: 540px) {{ .share-cover {{ padding: 0 12px; }} }}
    @media (prefers-color-scheme: dark) {{
      body:has(.share-cover) {{ background: #141c27; color: #edf3fa; }}
      .share-cover header, .share-cover section {{ border-color: #354559; }}
      .share-cover p {{ color: #a6b7cb; }}
    }}
  </style>
</head>
<body>
  <div id="app">
    <main class="share-cover">
      <header><img src="{logo}" alt="Yearly" width="26" height="26">成长时间线</header>
      <section>
        <h1>{title}</h1>
        <p>{description}</p>
      </section>
    </main>
  </div>
  <script type="module" src="{entry}"></script>
</body>
</html>''', status_code=status, headers={
        "Cache-Control": "no-store",
        "X-Robots-Tag": response.headers["X-Robots-Tag"],
    })


@router.get("/public/shares/{token}/avatar")
def share_avatar(
    token: str,
    redirect: bool = True,
    share=Depends(public_share),
    db=Depends(get_db),
    storage=Depends(get_storage),
):
    profiles = share_cover_profiles(db, share)
    if not profiles:
        raise HTTPException(404, "分享头像不存在")
    is_batch = share.batch_name is not None
    if is_batch or len(share.profiles) != 1:
        site = share_site()
        if not redirect:
            return {
                "url": f"{site}/api/public/shares/{token}/avatar",
                "status": "ready",
                "mime_type": "image/png",
            }
        cover = group_cover(db, storage, profiles, show_placeholders=is_batch)
        if share.expires_at <= now():
            raise HTTPException(404, "分享已失效或不存在")
        headers = {"Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow, noarchive"}
        if cover is None:
            return RedirectResponse(f"{site}/share-logo.png", status_code=302, headers=headers)
        return Response(content=cover, media_type="image/png", headers=headers)
    avatar = db.scalar(select(Media).where(Media.id == profiles[0].avatar_media_id, public_avatar_visibility()))
    if avatar is None:
        raise HTTPException(404, "分享头像不存在")
    file = next(
        (f for f in avatar.files if f.file_role == "original" and f.upload_status == "complete"),
        None,
    )
    if not file:
        raise HTTPException(404, "分享头像不存在")
    ttl = min(60, int((share.expires_at - now()).total_seconds()))
    if ttl < 1:
        raise HTTPException(404, "分享已失效或不存在")
    resource = preview_resource(db, file, "thumbnail", expires=ttl)
    if not resource["url"]:
        raise HTTPException(404, "分享头像正在准备")
    if redirect:
        return RedirectResponse(resource["url"], status_code=302)
    return resource


@router.post("/public/shares/{token}/visits")
def record_visit(
    request: Request, response: Response, share=Depends(public_share), db=Depends(get_db)
):
    client = request.cookies.get("yearly_share_client", "")
    if not re.fullmatch(r"[A-Za-z0-9_-]{43}", client):
        client = secrets.token_urlsafe(32)
    db.execute(
        insert(ShareVisit)
        .values(share_id=share.id, client_hash=token_hash(client), visit_count=1)
        .on_duplicate_key_update(visit_count=ShareVisit.visit_count + 1)
    )
    db.commit()
    response.set_cookie(
        "yearly_share_client", client,
        max_age=365 * 24 * 3600,
        path=settings().app_base_path + "/api/public/shares",
        httponly=True,
        secure=settings().cookie_secure,
        samesite="lax",
    )
    response.headers["Cache-Control"] = "no-store"
    return {"ok": True}


class DaySharing(BaseModel):
    share_allowed: bool


@router.put("/timeline/days/{day}/sharing")
def update_day_sharing(
    day: date, data: DaySharing, db=Depends(get_db), user=Depends(admin)
):
    preference = db.get(TimelineDay, day)
    if preference is None:
        preference = TimelineDay(timeline_date=day)
        db.add(preference)
    preference.share_allowed = data.share_allowed
    db.commit()
    return {"day": day, "share_allowed": preference.share_allowed}


def shared_queries(share):
    """Apply the same scope to the flat timeline and direct media access."""
    day = func.date(timeline_time())

    selection = share is not None and share.media_ids is not None
    batch_name = getattr(share, "batch_name", None)
    flat = selection or batch_name is not None

    def in_range(column):
        if flat:
            return ()
        limits = (column >= share.start_date, column <= share.end_date) if share else ()
        return (*limits, column.is_not(None))

    folders = select(TimelineFolder).where(
        TimelineFolder.status == "active",
        *in_range(TimelineFolder.timeline_date),
        sharing_visibility(TimelineFolder),
    )
    media = select(Media).where(
        Media.status == "active",
        Media.purpose == "memory",
        *in_range(day),
        sharing_visibility(Media),
        or_(
            Media.folder_id.is_(None),
            Media.folder_id.in_(folders.with_only_columns(TimelineFolder.id)),
        ),
    )
    events = select(Event).where(
        Event.status == "active",
        *in_range(func.date(Event.start_at)),
        sharing_visibility(Event),
    )
    if share is not None and getattr(share, "owner_scope_id", None) is not None:
        media = media.where(Media.owner_id == share.owner_scope_id)
        events = events.where(Event.created_by == share.owner_scope_id)
    profile_ids = getattr(share, "profile_ids", ())
    if profile_ids:
        media = filter_children(media, MediaChild, Media, profile_ids, "any")
        events = filter_children(events, EventChild, Event, profile_ids, "any")
    if selection:
        media = media.where(Media.id.in_(share.media_ids))
    if batch_name is not None:
        media = media.where(Media.batch_name == batch_name, Media.batch_name != "")
    if flat:
        events = events.where(literal(False))
    return media, events


def shareable_batch_media(name, owner_scope_id, profile_ids=()):
    scope = SimpleNamespace(media_ids=None, batch_name=name, owner_scope_id=owner_scope_id, profile_ids=profile_ids)
    media, _ = shared_queries(scope)
    return media


def root_query(share):
    media, events = shared_queries(share)
    if share is not None and (share.media_ids is not None or share.batch_name is not None):
        position = Media.sort_order
        if share.media_ids is not None:
            position = -case({mid: index for index, mid in enumerate(share.media_ids)}, value=Media.id, else_=0)
        return media.with_only_columns(
            literal("media").label("kind"), Media.id.label("id"),
            literal(share.start_date).label("day"),
            position.label("position"),
            Media.taken_at_local.label("taken"),
            Media.updated_at.label("changed"),
        ).subquery()
    return union_all(
        media.with_only_columns(
            literal("media").label("kind"),
            Media.id.label("id"),
            func.date(timeline_time()).label("day"),
            Media.sort_order.label("position"),
            Media.taken_at_local.label("taken"),
            Media.updated_at.label("changed"),
        ),
        events.with_only_columns(
            literal("event"),
            Event.id,
            func.date(Event.start_at),
            literal(0),
            Event.start_at,
            Event.updated_at,
        ),
    ).subquery()


@router.get("/shares/bounds")
def sharing_bounds(db=Depends(get_db), user=Depends(editor)):
    root = root_query(None)
    earliest, latest = db.execute(
        select(func.min(root.c.day), func.max(root.c.day))
    ).one()
    return {"earliest": earliest, "latest": latest}


def public_child_ages(db, media_ids):
    ages = defaultdict(list)
    if not media_ids:
        return ages
    rows = db.execute(
        select(
            MediaChild.media_id, Child.name, Child.nickname,
            Child.birthday, Media.taken_at_local,
        )
        .select_from(MediaChild)
        .join(Child, Child.id == MediaChild.child_id)
        .join(Media, Media.id == MediaChild.media_id)
        .where(
            MediaChild.media_id.in_(media_ids),
            Child.status == "active",
            Child.growth_enabled.is_(True),
            Child.birthday.is_not(None),
            or_(
                Child.profile_type == "child",
                (Child.profile_type == "person") & (Child.relationship == "孩子"),
            ),
            Media.time_unknown.is_(False),
            Media.taken_at_local.is_not(None),
        )
        .order_by(Child.sort_order, Child.id)
    )
    for media_id, name, nickname, birthday, taken in rows:
        ages[media_id].append({
            "name": nickname or name,
            "age": age_at(birthday, taken.date()),
        })
    return ages


def public_media(media, child_ages=None):
    # Only display names and derived ages from child profiles go into the payload.
    item = {
        "kind": "media",
        "id": media.id,
        "title": media.title,
        "media_type": media.media_type,
    }
    if media.media_type == "video" and (media.duration_ms or 0) > 0:
        item["duration_ms"] = media.duration_ms
    if child_ages:
        item["child_ages"] = child_ages
    return item


def entries(db, share, day, offset=0, limit=8, order="desc"):
    root = root_query(share)
    query = select(root).where(root.c.day == day)
    total = db.scalar(select(func.count()).select_from(query.subquery()))
    rows = (
        db.execute(
            query.order_by(
                root.c.position.desc(),
                root.c.taken.is_(None).asc(),
                root.c.taken.asc() if order == "asc" else root.c.taken.desc(),
                root.c.id.desc(),
                root.c.kind.desc(),
            )
            .offset(offset)
            .limit(limit)
        )
        .mappings()
        .all()
    )
    media_ids = [r["id"] for r in rows if r["kind"] == "media"]
    event_ids = [r["id"] for r in rows if r["kind"] == "event"]
    # Read card fields without hydrating child/EXIF/file relationships.
    media_map = {
        m.id: m
        for m in db.execute(
            select(Media.id, Media.title, Media.media_type, Media.duration_ms).where(
                Media.id.in_(media_ids)
            )
        )
    }
    child_ages = public_child_ages(db, media_ids)
    event_map = {
        e.id: e
        for e in db.execute(
            select(Event.id, Event.title, Event.content).where(Event.id.in_(event_ids))
        )
    }
    items = []
    for row in rows:
        if row["kind"] == "media":
            media_id = row["id"]
            items.append(public_media(media_map[media_id], child_ages.get(media_id)))
        else:
            event = event_map[row["id"]]
            items.append(
                {
                    "kind": "event",
                    "id": event.id,
                    "title": event.title,
                    "content": event.content,
                }
            )
    return {"day": day, "items": items, "total": total}


@router.get("/public/shares/{token}/dates")
def share_dates(share=Depends(public_share), db=Depends(get_db)):
    root = root_query(share)
    rows = db.execute(
        select(root.c.day, func.count(), func.sum(case((root.c.kind == "media", 1), else_=0)))
        .group_by(root.c.day)
        .order_by(root.c.day)
    ).all()
    return {
        "dates": [day for day, _, _ in rows],
        "total": sum(total for _, total, _ in rows),
        "media_counts": {str(day): int(count) for day, _, count in rows},
    }


@router.get("/public/shares/{token}")
def read_share(
    before: date | None = None,
    after: date | None = None,
    anchor: date | None = None,
    order: Literal["asc", "desc"] = "desc",
    backward: bool = False,
    share=Depends(public_share),
    db=Depends(get_db),
):
    root = root_query(share)
    query = select(root.c.day).distinct()
    ascending = (order == "asc") != backward
    if anchor:
        query = query.where(
            root.c.day >= anchor if ascending else root.c.day <= anchor
        )
    if before and not ascending:
        query = query.where(root.c.day < before)
    if after and ascending:
        query = query.where(root.c.day > after)
    days = db.scalars(
        query.order_by(root.c.day.asc() if ascending else root.c.day.desc()).limit(
            8
        )
    ).all()
    page = days[:7]
    if backward:
        page.reverse()
    return {
        "share": share_info(db, share),
        "days": [entries(db, share, d, order=order) for d in page],
        "next_before": days[6] if len(days) > 7 and not ascending else None,
        "next_after": days[6] if len(days) > 7 and ascending else None,
    }


@router.get("/public/shares/{token}/days/{day}")
def read_day(
    day: date,
    offset: int = Query(default=0, ge=0, le=1000000),
    order: Literal["asc", "desc"] = "desc",
    share=Depends(public_share),
    db=Depends(get_db),
):
    return entries(db, share, day, offset, 40, order=order)


@router.post("/public/shares/{token}/media/{mid}/visits")
def record_media_visit(mid: int, share=Depends(public_share), db=Depends(get_db)):
    media, _ = shared_queries(share)
    if db.scalar(media.with_only_columns(Media.id).where(Media.id == mid)) is None:
        raise HTTPException(404, "影像不存在")
    increment_media_visit(db, mid)
    db.commit()
    return {"ok": True}


@router.get("/public/shares/{token}/media/{mid}/url")
def preview_url(
    mid: int,
    purpose: Literal["thumbnail", "preview"] = "preview",
    live: bool = False,
    share=Depends(public_share),
    db=Depends(get_db),
):
    media_query, _ = shared_queries(share)
    media = db.scalar(media_query.where(Media.id == mid))
    if not media:
        raise HTTPException(404, "影像不存在")
    files = [f for f in media.files if f.upload_status == "complete"]
    role = "live_video" if live else "original"
    original = next((f for f in files if f.file_role == role), None)
    if not original:
        raise HTTPException(404, "影像不存在")
    file = next((f for f in files if f.file_role == "preview" and not live), original)
    ttl = min(60, int((share.expires_at - now()).total_seconds()))
    if ttl < 1:
        raise HTTPException(404, "分享已失效或不存在")
    source = original if purpose == "preview" and original.mime_type.startswith("video/") else file
    resource = preview_resource(db, source, purpose, expires=ttl)
    if resource["url"]:
        resource["expires_in"] = ttl
    return resource
