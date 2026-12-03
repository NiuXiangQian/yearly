"""Visibility in the family site and in public share links."""
from typing import Literal

from fastapi import HTTPException
from sqlalchemy import and_, func, or_, select
from sqlalchemy.orm import with_expression
from .models import Event, Media, TimelineDay, TimelineFolder


MediaRestriction = Literal["sharing_blocked", "admin_only"]


def family_visibility(model):
    blocked_days = select(TimelineDay.timeline_date).where(TimelineDay.share_allowed.is_(False))
    if model is TimelineFolder:
        day = TimelineFolder.timeline_date
    elif model is Media:
        day = func.date(func.coalesce(Media.timeline_date, Media.taken_at_local))
    else:
        day = func.date(Event.start_at)
    conditions = [model.share_allowed.is_(True), or_(day.is_(None), day.not_in(blocked_days))]
    if model is Media:
        conditions.append(~Media.batch_hidden)
    return and_(*conditions)


def media_link_sharing():
    return and_(Media.link_share_allowed.is_(True), Media.batch_share_allowed)


def sharing_visibility(model):
    visibility = family_visibility(model)
    return and_(visibility, media_link_sharing()) if model is Media else visibility


def visible_media_folder():
    folders = select(TimelineFolder.id).where(
        TimelineFolder.status == "active", family_visibility(TimelineFolder)
    ).correlate(None)
    return or_(Media.folder_id.is_(None), Media.folder_id.in_(folders))


def media_family_visibility():
    return and_(family_visibility(Media), visible_media_folder())


def media_visibility_option():
    return with_expression(Media.admin_only, ~media_family_visibility())


def visible_query(query, model, user):
    if user.role == "admin":
        return query
    return query.where(media_family_visibility() if model is Media else family_visibility(model))


def visible_media_query(query, user, restriction: MediaRestriction | None):
    if restriction is None:
        return visible_query(query, Media, user)
    if user.role == "admin":
        allowed = media_family_visibility()
        if restriction == "sharing_blocked":
            allowed = and_(allowed, media_link_sharing())
        return query.where(~allowed)
    if restriction == "admin_only":
        return query.where(False)
    return visible_query(query.where(~media_link_sharing()), Media, user)


def visible_row(db, model, row_id, user, *options):
    statement = select(model).where(model.id == row_id).options(*options)
    row = db.scalar(visible_query(statement, model, user))
    if row is None:
        raise HTTPException(404, "记录不存在")
    return row
