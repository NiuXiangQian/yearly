"""Ownership and transaction-scoped history for account and content changes."""

from fastapi import HTTPException
from fastapi.encoders import jsonable_encoder
from sqlalchemy import event, inspect, select
from sqlalchemy.orm import Session, object_session

from .db import now
from .models import (
    AuditLog,
    Child,
    Event,
    Media,
    MediaBatchSetting,
    TimelineDay,
    TimelineFolder,
    TimelineShare,
    User,
)

TRACKED = (User, Child, Media, MediaBatchSetting, TimelineFolder, TimelineDay, TimelineShare, Event)


def can_edit(user, row):
    owner = (
        row.created_by
        if isinstance(row, (Event, TimelineShare))
        else getattr(row, "owner_id", None)
    )
    return user is not None and (
        user.role == "admin" or (user.role == "member" and owner == user.id)
    )


def require_editable(user, row):
    if not can_edit(user, row):
        raise HTTPException(403, "此内容已锁定，只能修改自己添加的内容")
    return row


def lock_family_profile(db, profile_id):
    return db.get(Child, profile_id, with_for_update=True, populate_existing=True)


def family_profile_account(db, profile_id):
    return db.scalar(
        select(User).where(User.family_profile_id == profile_id).with_for_update()
        .execution_options(populate_existing=True)
    )


def validate_account_profile(db, profile_id, user_id=None):
    if profile_id is None:
        return
    profile = lock_family_profile(db, profile_id)
    if profile is None or profile.status == "deleted" or profile.profile_type == "pet":
        raise HTTPException(422, "请选择有效的人物档案")
    linked = family_profile_account(db, profile_id)
    if linked is not None and linked.id != user_id:
        raise HTTPException(409, "该家人档案已关联其他账号")


def load_display_names(db, rows):
    """Read just the names referenced by the current page within this request."""
    ids = {uid for row in rows for uid in (getattr(row, "owner_id", None), getattr(row, "created_by", None),
                                          row.updated_by) if uid}
    ids.update(uid for row in rows if isinstance(row, Media) for child in row.children
               for uid in (child.owner_id, child.updated_by) if uid)
    db.info["display_names"] = {uid: nickname or username for uid, nickname, username in
        db.execute(select(User.id, User.nickname, User.username).where(User.id.in_(ids)))} if ids else {}


def modification_data(row):
    db = object_session(row)
    actor = db.info.get("actor") if db else None
    def display_name(uid):
        if not db or not uid:
            return None
        names = db.info.get("display_names", {})
        if uid in names:
            return names[uid]
        user = db.get(User, uid)
        return user.display_name if user else None

    owner_id = (
        row.created_by
        if isinstance(row, (Event, TimelineShare))
        else getattr(row, "owner_id", None)
    )
    return {
        "can_edit": can_edit(actor, row),
        "owner_name": display_name(owner_id),
        "updated_by_name": display_name(row.updated_by),
    }


def record_change(db, row, changes, action="update"):
    actor = db.info.get("actor")
    if not actor or not changes:
        return
    row.updated_by = actor.id
    row.updated_at = now()
    db.add(
        AuditLog(
            actor_id=actor.id,
            actor_name=actor.display_name,
            resource_type=row.__tablename__,
            resource_id=str(
                row.timeline_date if isinstance(row, TimelineDay) else row.id
            ),
            action=action,
            changes=jsonable_encoder(changes),
        )
    )


@event.listens_for(Session, "before_flush")
def capture_changes(db, flush_context, instances):
    actor = db.info.get("actor")
    if not actor:
        return
    pending = []
    for row in list(db.new) + list(db.dirty) + list(db.deleted):
        if not isinstance(row, TRACKED):
            continue
        state = inspect(row)
        changes = {}
        for column in row.__table__.columns:
            key = column.key
            if key in {"updated_at", "updated_by", "token_hash"}:
                continue
            history = state.attrs[key].history
            if not history.has_changes():
                continue
            if key == "password_hash":
                changes["password"] = {"changed": True}
            else:
                changes[key] = {
                    "before": history.deleted[0] if history.deleted else None,
                    "after": getattr(row, key),
                }
        if not changes:
            continue
        row.updated_by = actor.id
        row.updated_at = now()
        pending.append(
            (
                row,
                changes,
                "create"
                if row in db.new
                else "delete"
                if row in db.deleted
                else "update",
            )
        )
    db.info["audit_pending"] = pending


@event.listens_for(Session, "after_flush_postexec")
def save_changes(db, flush_context):
    for row, changes, action in db.info.pop("audit_pending", []):
        record_change(db, row, changes, action)
