import hashlib
import time
from urllib.parse import urlsplit, parse_qs
from datetime import timedelta
import pytest
from sqlalchemy import select
from app.db import now
from app.models import Media, MediaVisit, TimelineShare, ShareVisit, User, VideoPreview, MediaFile
from conftest import add_display_preview, upload, file_payload
from test_folders import folder


def share(context, **kwargs):
    response = context.client.post(
        "/api/shares",
        json={
            "start_date": "2024-03-31",
            "end_date": "2024-04-02",
            "hours": 24,
            **kwargs,
        },
    )
    assert response.status_code == 200, response.text
    return response.json()


def public(context, data):
    context.client.cookies.clear()
    return "/api/public/shares/" + data["token"]


def preview_ticket(url, max_ttl=60):
    parts = urlsplit(url)
    assert parts.netloc == "testserver" and parts.path == "/api/cached-preview"
    query = parse_qs(parts.query, keep_blank_values=True)
    assert 0 < int(query["expires"][0]) - int(time.time()) <= max_ttl
    return query


def test_share_visit_counts_and_client_deduplication(context):
    data = share(context)
    assert data["visit_count"] == data["visitor_count"] == 0
    base = public(context, data)
    # Reading pages and preview metadata must not count as additional visits.
    for suffix in ["", "/dates", "/days/2024-03-31"]:
        assert context.client.get(base + suffix).status_code == 200
    first = context.client.post(base + "/visits", json={})
    assert first.status_code == 200
    cookie = context.client.cookies.get("yearly_share_client")
    assert "HttpOnly" in first.headers["set-cookie"]
    assert context.client.post(base + "/visits", json={}).status_code == 200
    assert context.client.cookies.get("yearly_share_client") == cookie
    context.client.cookies.clear()
    assert context.client.post(base + "/visits", json={}).status_code == 200
    with context.db() as db:
        visits = db.scalars(select(ShareVisit).where(ShareVisit.share_id == data["id"])).all()
        assert sorted(v.visit_count for v in visits) == [1, 2]
        assert cookie not in [v.client_hash for v in visits]
    context.client.cookies.set("yearly_session", "admin")
    result = context.client.get("/api/shares").json()[0]
    assert result["visit_count"] == 3
    assert result["visitor_count"] == 2
    # A copied link has independent counters, while the same client can visit it.
    copied = context.client.post(f'/api/shares/{data["id"]}/copy', json={}).json()
    assert copied["visit_count"] == copied["visitor_count"] == 0
    assert context.client.post(f'/api/public/shares/{copied["token"]}/visits', json={}).status_code == 200
    results = {s["id"]: s for s in context.client.get("/api/shares").json()}
    assert results[data["id"]]["visit_count"] == 3
    assert results[copied["id"]]["visitor_count"] == 1
    # Stats belong to the management response, not the public payload.
    assert "visitor_count" not in context.client.get(base).json()["share"]


def test_media_visit_count_follows_the_file_across_app_and_shares(context):
    first = upload(context)
    add_display_preview(context, first)
    first_id = first["media_id"]
    second_id = upload(context)["media_id"]
    both = share(context, start_date=None, end_date=None, media_ids=[first_id, second_id])
    single = share(context, start_date=None, end_date=None, media_ids=[first_id])
    base = public(context, both)
    other = public(context, single)
    client = context.client

    assert client.get(f"{base}/media/{first_id}/url?purpose=thumbnail").status_code == 200
    assert client.get(f"{base}/media/{first_id}/url").status_code == 200
    day = client.get(base).json()["days"][0]
    assert all("visit_count" not in item for item in day["items"])

    assert client.post(f"{base}/media/{first_id}/visits", json={}).json() == {"ok": True}
    assert client.post(f"{other}/media/{first_id}/visits", json={}).json() == {"ok": True}
    assert client.post(f"{other}/media/{second_id}/visits", json={}).status_code == 404
    items = client.get(f'{base}/days/{day["day"]}').json()["items"]
    assert items == day["items"]

    visit = f"/api/media/{first_id}/visits"
    app_timeline = "/api/timeline?include_media_visits=true"
    assert client.post(visit, json={}).status_code == 401
    assert client.get(app_timeline).status_code == 401
    client.cookies.set("yearly_session", "viewer")
    assert client.post(visit, json={}, headers={"X-CSRF-Token": "csrf-viewer"}).json() == {"visit_count": 3}
    client.cookies.set("yearly_session", "admin")
    items = client.get(app_timeline).json()["items"]
    assert {item["id"]: item["visit_count"] for item in items} == {first_id: 3, second_id: 0}
    assert all("visit_count" not in item for item in client.get("/api/timeline").json()["items"])
    assert client.get(f"/api/media/{first_id}?include_media_visits=true").json()["visit_count"] == 3

    with context.db() as db:
        db.get(Media, second_id).share_allowed = False
        db.commit()
    client.cookies.set("yearly_session", "viewer")
    assert client.post(f"/api/media/{second_id}/visits", json={}, headers={"X-CSRF-Token": "csrf-viewer"}).status_code == 404
    with context.db() as db:
        assert db.get(MediaVisit, second_id) is None


@pytest.mark.parametrize("invalid", ["expired", "revoked", "owner_inactive", "missing"])
def test_unavailable_share_does_not_record_visit(context, invalid):
    mid = upload(context)["media_id"]
    data = share(context)
    with context.db() as db:
        row = db.get(TimelineShare, data["id"])
        if invalid == "expired":
            row.expires_at = now() - timedelta(seconds=1)
        elif invalid == "revoked":
            row.revoked = True
        elif invalid == "owner_inactive":
            db.get(User, row.created_by).active = False
        db.commit()
    base = public(context, data)
    if invalid == "missing":
        base = "/api/public/shares/missing"
    assert context.client.post(base + "/visits", json={}).status_code == 404
    assert context.client.post(f"{base}/media/{mid}/visits", json={}).status_code == 404
    with context.db() as db:
        assert db.scalars(select(ShareVisit)).all() == []
        assert db.scalars(select(MediaVisit)).all() == []


@pytest.mark.parametrize("hours", [0, 169, -1, 1.5])
def test_duration_validation(context, hours):
    assert (
        context.client.post(
            "/api/shares",
            json={
                "start_date": "2024-03-31",
                "end_date": "2024-04-02",
                "hours": hours,
            },
        ).status_code
        == 422
    )


@pytest.mark.parametrize("hours", [1, 168])
def test_duration_boundaries_and_token_not_exported(context, hours):
    data = share(context, hours=hours)
    with context.db() as db:
        row = db.get(TimelineShare, data["id"])
        assert row.token_hash == hashlib.sha256(data["token"].encode()).hexdigest()
        assert (
            hours * 3600 - 5 <= (row.expires_at - now()).total_seconds() <= hours * 3600
        )
    assert "token" not in context.client.get("/api/shares").json()[0]
    assert (
        "timeline_share"
        not in context.client.get("/api/export/manifest").json()["tables"]
    )
    assert (
        context.client.post(
            "/api/shares",
            json={
                "start_date": "2024-04-02",
                "end_date": "2024-03-31",
            },
        ).status_code
        == 422
    )


def test_content_permissions_and_direct_access(context):
    uploaded = upload(context)
    add_display_preview(context, uploaded)
    visible = uploaded["media_id"]
    blocked = upload(context)["media_id"]
    outside = upload(context, taken="2024-04-03T12:00:00")["media_id"]
    day_hidden = upload(context, taken="2024-04-01T12:00:00")["media_id"]
    f = folder(context)
    folder_hidden = upload(context)["media_id"]
    context.client.post(
        "/api/folders/move-media",
        json={"folder_id": f["id"], "media_ids": [folder_hidden]},
    )
    avatar = upload(context)["media_id"]
    with context.db() as db:
        db.get(Media, avatar).purpose = "avatar"
        db.commit()
    assert (
        context.client.put(
            f"/api/media/{blocked}", json={"share_allowed": False}
        ).status_code
        == 200
    )
    assert (
        context.client.put(
            f"/api/folders/{f['id']}", json={"name": f["name"], "share_allowed": False}
        ).status_code
        == 200
    )
    assert (
        context.client.put(
            "/api/timeline/days/2024-04-01/sharing", json={"share_allowed": False}
        ).status_code
        == 200
    )
    data = share(context)
    base = public(context, data)
    response = context.client.get(base)
    assert response.status_code == 200
    assert "no-store" in response.headers["cache-control"]
    assert "noindex" in response.headers["x-robots-tag"]
    assert context.client.get(base + "/dates").json() == {
        "dates": ["2024-03-31"], "total": 1, "media_counts": {"2024-03-31": 1},
    }
    items = response.json()["days"][0]["items"]
    assert [m["id"] for m in items] == [visible]
    assert set(items[0]) == {"kind", "id", "title", "media_type"}
    for mid in [blocked, outside, day_hidden, folder_hidden, avatar]:
        assert context.client.post(f"{base}/media/{mid}/visits", json={}).status_code == 404
        for purpose in ["thumbnail", "preview"]:
            assert (
                context.client.get(
                    f"{base}/media/{mid}/url?purpose={purpose}"
                ).status_code
                == 404
            )
    assert context.client.get(f'{base}/folders/{f["id"]}').status_code == 404
    assert context.client.get(base + "/days/2024-04-01").json()["items"] == []
    resource = context.client.get(f"{base}/media/{visible}/url").json()
    assert preview_ticket(resource["url"])["mime"] == ["image/webp"]
    assert resource["expires_in"] == 60
    assert (
        context.client.get(f"{base}/media/{visible}/url?purpose=original").status_code
        == 422
    )
    for path in ["/api/media", "/api/events", "/api/children", "/api/shares"]:
        assert context.client.get(path).status_code == 401


def test_folder_members_are_flattened_and_keep_sharing_permissions(context):
    f = folder(context)
    ids = [upload(context)["media_id"] for _ in range(5)]
    context.client.post(
        "/api/folders/move-media", json={"folder_id": f["id"], "media_ids": ids}
    )
    event = context.client.post(
        "/api/events",
        json={
            "title": "Shared diary",
            "content": "A happy day",
            "start_at": "2024-03-31T12:00:00",
            "media_ids": ids,
            "cover_media_id": ids[0],
        },
    )
    assert event.status_code == 200, event.text
    for mid in ids[:2]:
        assert (
            context.client.put(
                f"/api/media/{mid}", json={"share_allowed": False}
            ).status_code
            == 200
        )
    data = share(context)
    base = public(context, data)
    items = context.client.get(base).json()["days"][0]["items"]
    assert {m["id"] for m in items if m["kind"] == "media"} == set(ids[2:])
    assert len(items) == 4
    diary = next(m for m in items if m["kind"] == "event")
    assert set(diary) == {"id", "kind", "title", "content"}
    indexed = context.client.get(base + "/dates").json()
    assert indexed["total"] == 4 and indexed["media_counts"] == {"2024-03-31": 3}
    assert (
        context.client.get(base + "/days/2024-03-31?offset=4").json()["items"] == []
    )


def test_day_fold_and_mixed_order(context):
    ids = [upload(context)["media_id"] for _ in range(10)]
    folder(context)
    diary = context.client.post("/api/events", json={
        "title": "Diary", "start_at": "2024-03-31T12:00:00",
    }).json()
    with context.db() as db:
        db.get(Media, ids[0]).sort_order = 20
        db.commit()
    data = share(context)
    base = public(context, data)
    day = context.client.get(base).json()["days"][0]
    assert day["total"] == 11 and len(day["items"]) == 8
    assert day["items"][0]["id"] == ids[0]
    assert (day["items"][1]["kind"], day["items"][1]["id"]) == ("event", diary["id"])
    more = context.client.get(base + "/days/2024-03-31?offset=8").json()["items"]
    assert len(more) == 3
    keys = [(m["kind"], m["id"]) for m in day["items"] + more]
    assert len(set(keys)) == 11


def test_expiry_revocation_owner_and_ttl(context):
    uploaded = upload(context)
    add_display_preview(context, uploaded)
    mid = uploaded["media_id"]
    data = share(context)
    base = public(context, data)
    with context.db() as db:
        db.get(TimelineShare, data["id"]).expires_at = now() + timedelta(seconds=20)
        db.commit()
    resource = context.client.get(f"{base}/media/{mid}/url").json()
    preview_ticket(resource["url"], max_ttl=20)
    assert 1 <= resource["expires_in"] <= 20
    with context.db() as db:
        db.get(TimelineShare, data["id"]).expires_at = now() - timedelta(seconds=1)
        db.commit()
    for suffix in ["", "/dates", "/days/2024-03-31", f"/media/{mid}/url", "/folders/1"]:
        assert context.client.get(base + suffix).status_code == 404
    context.client.cookies.set("yearly_session", "admin")
    data = share(context)
    assert context.client.delete("/api/shares/" + str(data["id"])).status_code == 200
    assert context.client.get(public(context, data)).status_code == 404
    context.client.cookies.set("yearly_session", "admin")
    data = share(context)
    with context.db() as db:
        db.get(User, 1).active = False
        db.commit()
    assert context.client.get(public(context, data)).status_code == 404
    assert context.client.get("/api/public/shares/invalid").status_code == 404


def test_share_management_permissions_and_csrf(context):
    data = share(context)
    client = context.client
    client.cookies.set("yearly_session", "viewer")
    client.headers["X-CSRF-Token"] = "csrf-viewer"
    assert (
        client.post(
            "/api/shares", json={"start_date": "2024-01-01", "end_date": "2024-12-31"}
        ).status_code
        == 403
    )
    assert client.delete("/api/shares/" + str(data["id"])).status_code == 403
    client.cookies.set("yearly_session", "member")
    client.headers["X-CSRF-Token"] = "csrf-member"
    assert client.get("/api/shares").json() == []
    assert client.delete("/api/shares/" + str(data["id"])).status_code == 404
    own = share(context)
    assert client.delete("/api/shares/" + str(own["id"])).status_code == 200
    client.headers["X-CSRF-Token"] = "invalid"
    assert (
        client.post(
            "/api/shares", json={"start_date": "2024-01-01", "end_date": "2024-12-31"}
        ).status_code
        == 403
    )


def test_saved_links_can_be_managed_by_creator_and_admin(context):
    client = context.client
    client.cookies.set("yearly_session", "member")
    client.headers["X-CSRF-Token"] = "csrf-member"
    data = share(context)
    path = f"/api/shares/{data['id']}"
    record = client.get("/api/shares").json()[0]
    assert record["link_available"] and record["can_copy"]
    assert "token" not in record
    result = client.get(path + "/link")
    assert result.json() == {"token": data["token"]}
    assert result.headers["Cache-Control"] == "no-store"
    client.cookies.set("yearly_session", "admin")
    client.headers["X-CSRF-Token"] = "csrf-admin"
    assert client.get("/api/shares").json()[0]["link_available"]
    assert client.get(path + "/link").status_code == 200
    assert client.post(path + "/copy", json={}).status_code == 200
    assert client.delete(path).status_code == 200
    client.cookies.set("yearly_session", "member")
    assert client.get(path + "/link").status_code == 404


def test_legacy_share_can_be_copied_without_invalidating_its_url(context):
    client = context.client
    mid = upload(context)["media_id"]
    data = share(context, start_date=None, end_date=None, media_ids=[mid])
    old_token = "synthetic-legacy-token"
    with context.db() as db:
        record = db.get(TimelineShare, data["id"])
        record.token_hash = hashlib.sha256(old_token.encode()).hexdigest()
        db.commit()
    path = f"/api/shares/{data['id']}"
    assert not client.get("/api/shares").json()[0]["link_available"]
    assert client.get(path + "/link").status_code == 409
    result = client.post(path + "/copy", json={"hours": 12})
    assert result.status_code == 200
    new = result.json()
    assert new["id"] != data["id"] and new["scope"] == "selection"
    assert client.get(f"/api/shares/{new['id']}/link").json()["token"] == new["token"]
    client.cookies.clear()
    for token in [old_token, new["token"]]:
        result = client.get(f"/api/public/shares/{token}")
        assert result.status_code == 200
        assert [item["id"] for item in result.json()["days"][0]["items"]] == [mid]


def test_video_only_returns_compressed_preview(context):
    file = file_payload(name="clip.mp4")
    file["mime_type"] = "video/mp4"
    uploaded = upload(context, files=[file], media_type="video", duration_ms=90_750)
    mid = uploaded["media_id"]
    data = share(context)
    base = public(context, data)
    for path in (base, base + "/days/2024-03-31"):
        response = context.client.get(path)
        assert response.status_code == 200
        payload = response.json()
        item = (payload["days"][0] if "days" in payload else payload)["items"][0]
        assert item == {
            "kind": "media", "id": mid, "title": "", "media_type": "video", "duration_ms": 90_750,
        }
    assert context.client.get(f"{base}/media/{mid}/url").json()["url"] is None
    with context.db() as db:
        db.add(
            VideoPreview(
                sha256=file["sha256"],
                status="ready",
                object_key="derived.mp4",
                file_size=123,
                error="",
            )
        )
        db.commit()
    ticket = preview_ticket(context.client.get(f"{base}/media/{mid}/url").json()["url"])
    assert ticket["key"] == ["derived.mp4"] and ticket["mime"] == ["video/mp4"]


def test_day_pagination_and_diary_exclusion(context):
    from datetime import datetime
    from app.models import Event

    with context.db() as db:
        for day in range(1, 10):
            db.add(
                Event(
                    title=f"Day {day}",
                    content="Public story",
                    start_at=datetime(2024, 4, day),
                    created_by=1,
                    status="active",
                )
            )
        db.commit()
        hidden = db.scalar(select(Event.id).where(Event.title == "Day 5"))
    assert (
        context.client.put(
            f"/api/events/{hidden}",
            json={
                "title": "Day 5",
                "start_at": "2024-04-05T00:00:00",
                "share_allowed": False,
            },
        ).status_code
        == 200
    )
    data = share(context, start_date="2024-04-01", end_date="2024-04-09")
    base = public(context, data)
    first = context.client.get(base).json()
    assert len(first["days"]) == 7
    assert first["next_before"] == "2024-04-02"
    assert "2024-04-05" not in [d["day"] for d in first["days"]]
    second = context.client.get(base + "?before=" + first["next_before"]).json()
    assert [d["day"] for d in second["days"]] == ["2024-04-01"]
    assert second["next_before"] is None
    for order, boundary, expected in [
        ("desc", "after=2024-04-02", [9, 8, 7, 6, 4, 3]),
        ("asc", "before=2024-04-09", [1, 2, 3, 4, 6, 7, 8]),
    ]:
        window = context.client.get(f"{base}?order={order}&backward=true&{boundary}").json()
        assert [d["day"] for d in window["days"]] == [f"2024-04-{day:02}" for day in expected]
    assert context.client.get(base + "/days/2024-04-05").json()["items"] == []


def test_permissions_apply_to_existing_links_and_survive_other_edits(context):
    mid = upload(context)["media_id"]
    f = folder(context)
    context.client.post(
        "/api/folders/move-media", json={"folder_id": f["id"], "media_ids": [mid]}
    )
    links = [share(context), share(context)]
    bases = ["/api/public/shares/" + item["token"] for item in links]
    for base in bases:
        assert context.client.get(f"{base}/media/{mid}/url").status_code == 200
    result = context.client.put(f"/api/media/{mid}", json={"share_allowed": False})
    assert result.status_code == 200 and result.json()["share_allowed"] is False
    # Editing another field with an older client must not re-enable sharing.
    assert (
        context.client.put(f"/api/media/{mid}", json={"title": "Still private"}).json()[
            "share_allowed"
        ]
        is False
    )
    for base in bases:
        assert context.client.get(f"{base}/media/{mid}/url").status_code == 404
        assert context.client.get(base).json()["days"] == []
    assert context.client.get(f"/api/media/{mid}").status_code == 200
    context.client.put(f"/api/media/{mid}", json={"share_allowed": True})
    context.client.put(
        f'/api/folders/{f["id"]}', json={"name": f["name"], "share_allowed": False}
    )
    assert (
        context.client.put(f'/api/folders/{f["id"]}', json={"name": "New name"}).json()[
            "share_allowed"
        ]
        is False
    )
    for base in bases:
        assert context.client.get(f"{base}/media/{mid}/url").status_code == 404
        assert context.client.get(base).json()["days"] == []
    context.client.put(
        f'/api/folders/{f["id"]}', json={"name": f["name"], "share_allowed": True}
    )
    context.client.put(
        "/api/timeline/days/2024-03-31/sharing", json={"share_allowed": False}
    )
    assert context.client.get("/api/timeline").json()["day_sharing"] == {
        "2024-03-31": False
    }
    for base in bases:
        assert context.client.get(base).json()["days"] == []
        assert context.client.get(f"{base}/media/{mid}/url").status_code == 404
    context.client.put(
        "/api/timeline/days/2024-03-31/sharing", json={"share_allowed": True}
    )
    for base in bases:
        assert context.client.get(f"{base}/media/{mid}/url").status_code == 200


def test_day_permissions_and_removed_selection_contract(context):
    client = context.client
    assert (
        client.post(
            "/api/shares",
            json={
                "start_date": "2024-03-31",
                "end_date": "2024-04-02",
                "exclusions": {"media": [1]},
            },
        ).status_code
        == 422
    )
    client.cookies.set("yearly_session", "viewer")
    client.headers["X-CSRF-Token"] = "csrf-viewer"
    assert (
        client.put(
            "/api/timeline/days/2024-03-31/sharing", json={"share_allowed": False}
        ).status_code
        == 403
    )
    client.cookies.clear()
    assert (
        client.put(
            "/api/timeline/days/2024-03-31/sharing", json={"share_allowed": False}
        ).status_code
        == 401
    )


def test_backup_preserves_content_and_day_sharing_permissions(context):
    import json
    from sqlalchemy import delete
    from app.backup import TABLES, restore_manifest
    from app.models import UploadTask

    mid = upload(context)["media_id"]
    context.client.put(f"/api/media/{mid}", json={"share_allowed": False})
    context.client.put(
        "/api/timeline/days/2024-03-31/sharing", json={"share_allowed": False}
    )
    document = context.client.get("/api/export/manifest").json()
    assert document["tables"]["media"][0]["share_allowed"] is False
    day = document["tables"]["timeline_day"][0]
    assert day["timeline_date"] == "2024-03-31" and day["share_allowed"] is False
    assert day["updated_by"] == 1 and day["updated_at"]
    target = context.tmp_path / "sharing-backup.json"
    target.write_text(json.dumps(document))
    with context.db() as db:
        db.execute(delete(UploadTask))
        for model in reversed(TABLES):
            db.execute(delete(model))
        db.commit()
    restore_manifest(target, 1)
    assert context.client.get(f"/api/media/{mid}").json()["share_allowed"] is False
    assert (
        context.client.get("/api/timeline").json()["day_sharing"]["2024-03-31"] is False
    )


def test_public_signing_cannot_cross_share_ranges_or_choose_another_object(
    context, monkeypatch
):
    from unittest.mock import Mock

    allowed = upload(context)
    preview = add_display_preview(context, allowed)
    other = upload(context, taken="2024-04-02T12:00:00")
    one = share(context, start_date="2024-03-31", end_date="2024-03-31")
    two = share(context, start_date="2024-04-02", end_date="2024-04-02")
    from app import storage
    signer = Mock(wraps=storage.cached_preview_url)
    monkeypatch.setattr(storage, "cached_preview_url", signer)
    base = public(context, one)
    for suffix in ["", "?purpose=thumbnail", "?live=true"]:
        assert (
            context.client.get(
                f'{base}/media/{other["media_id"]}/url{suffix}'
            ).status_code
            == 404
        )
    assert signer.call_count == 0
    # Client-supplied file identifiers, object paths and download flags cannot choose the signed object.
    result = context.client.get(
        f'{base}/media/{allowed["media_id"]}/url?fid={other["tasks"][0]["file_id"]}&object_key=elsewhere.jpg&download=true'
    )
    assert result.status_code == 200
    ticket = preview_ticket(result.json()["url"])
    assert ticket["key"] == [preview.image_key]
    other_base = "/api/public/shares/" + two["token"]
    assert (
        context.client.get(f'{other_base}/media/{allowed["media_id"]}/url').status_code
        == 404
    )
    # A share token never authenticates the private original-download route.
    assert (
        context.client.get(
            f'/api/media/{allowed["media_id"]}/files/{allowed["tasks"][0]["file_id"]}/url?purpose=original&token={one["token"]}'
        ).status_code
        == 401
    )
