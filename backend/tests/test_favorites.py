from datetime import date

from sqlalchemy import select

from app.models import Event, Media, MediaFavorite
from conftest import upload
from test_shares import public, share


def sign_in(client, role):
    client.cookies.set("yearly_session", role)
    client.headers["X-CSRF-Token"] = "csrf-" + role


def test_favorites_are_personal_idempotent_and_visible_to_viewers(context):
    client = context.client
    with context.db() as db:
        photo = Media(owner_id=1, media_type="photo", status="active")
        db.add(photo)
        db.commit()
        mid = photo.id
    path = f"/api/media/{mid}"
    sign_in(client, "viewer")
    for _ in range(2):
        assert client.put(path + "/favorite").json() == {"is_favorite": True}
    assert client.get(path).json()["is_favorite"] is True
    assert client.get("/api/timeline").json()["items"][0]["is_favorite"] is True
    sign_in(client, "admin")
    assert client.get(path).json()["is_favorite"] is False
    assert client.get("/api/timeline?favorites_only=true").json()["total"] == 0
    assert client.put(path + "/favorite").status_code == 200
    sign_in(client, "viewer")
    for _ in range(2):
        assert client.delete(path + "/favorite").json() == {"is_favorite": False}
    assert client.get(path).json()["is_favorite"] is False
    with context.db() as db:
        assert db.scalars(select(MediaFavorite.user_id)).all() == [1]
        assert db.get(Media, mid).updated_by is None


def test_favorites_paginate_with_visibility_dates_and_positions(context):
    client = context.client
    with context.db() as db:
        rows = [Media(owner_id=1, media_type=kind, status="active", timeline_date=date(2026, 1, day))
                for day, kind in enumerate(["photo", "live_photo", "video", "photo"], 1)]
        db.add_all(rows)
        db.add(Event(title="Diary", status="active", created_by=1))
        db.commit()
    sign_in(client, "member")
    for row in rows[:3]:
        assert client.put(f"/api/media/{row.id}/favorite").status_code == 200
    with context.db() as db:
        db.get(Media, rows[0].id).share_allowed = False
        db.commit()
    assert client.put(f"/api/media/{rows[0].id}/favorite").status_code == 404
    params = dict(favorites_only=True, group_folders=True, include_dates=True, page_size=1, media_positions=True)
    page = client.get("/api/timeline", params=params).json()
    assert page["total"] == 2 and page["dates"] == ["2026-01-02", "2026-01-03"]
    assert page["items"][0]["id"] == rows[2].id
    second = client.get("/api/timeline", params={**params, "cursor": page["next_cursor"]}).json()
    assert second["items"][0]["id"] == rows[1].id
    assert second["items"][0]["media_position"]["index"] == 2
    assert second["next_cursor"] is None
    with context.db() as db:
        db.get(Media, rows[2].id).status = "deleted"
        db.commit()
    assert client.put(f"/api/media/{rows[2].id}/favorite").status_code == 404
    assert client.get("/api/timeline", params=params).json()["total"] == 1
    with context.db() as db:
        db.get(Media, rows[2].id).status = "active"
        db.commit()
    assert client.get("/api/timeline", params=params).json()["total"] == 2


def test_favorites_require_a_session_csrf_and_a_memory(context):
    client = context.client
    with context.db() as db:
        avatar = Media(owner_id=1, media_type="photo", purpose="avatar", status="active")
        photo = Media(owner_id=1, media_type="photo", status="active")
        db.add_all([avatar, photo])
        db.commit()
    assert client.put(f"/api/media/{avatar.id}/favorite").status_code == 404
    path = f"/api/media/{photo.id}/favorite"
    del client.headers["X-CSRF-Token"]
    assert client.put(path).status_code == 403
    assert client.get("/api/timeline?favorites_only=true").json()["total"] == 0
    client.cookies.clear()
    assert client.put(path).status_code == 401
    assert client.get("/api/timeline?favorites_only=true").status_code == 401


def test_share_never_exposes_the_creators_favorite(context):
    mid = upload(context)["media_id"]
    assert context.client.put(f"/api/media/{mid}/favorite").status_code == 200
    link = share(context, start_date=None, end_date=None, media_ids=[mid])
    path = public(context, link)
    page = context.client.get(path).json()
    assert page["days"][0]["items"][0]["id"] == mid
    assert "is_favorite" not in page["days"][0]["items"][0]
