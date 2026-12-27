from datetime import date
from sqlalchemy import select, func

from app.models import Media, TimelineShare, UploadNotice, TimelineDay
from conftest import upload


def switch(client, role):
    client.cookies.set("yearly_session", role)
    client.headers["X-CSRF-Token"] = "csrf-" + role


def test_notices_private_idempotent_and_revocable(context):
    c = context.client
    first = upload(context)
    mid = first["media_id"]
    old = upload(context, taken="2014-01-03T10:00:00")["media_id"]
    assert c.get("/api/family/updates/summary").json()["unread"] == 0
    assert c.post(f"/api/uploads/{first['tasks'][0]['id']}/complete", json={}).is_success
    switch(c, "viewer")
    url = "/api/family/updates"
    r = c.get(url, params={"limit": 1})
    assert "no-store" in r.headers["cache-control"]
    page = r.json()
    assert page["unread"] == 2 and page["items"][0]["id"] == old
    cursor = page["next_cursor"]
    assert c.get(url, params={"before": cursor}).json()["items"][0]["id"] == mid
    for _ in range(2):
        assert c.post(url + "/read", json={"ids": [cursor]}).json()["unread"] == 1
    assert c.get(url + "?unread_only=true").json()["items"][0]["id"] == mid
    switch(c, "member")
    assert c.post(url + "/read", json={"ids": [cursor]}).json()["unread"] == 2
    with context.db() as db:
        assert db.scalar(select(func.count()).select_from(UploadNotice)) == 4
        db.get(Media, mid).share_allowed = False
        db.get(Media, old).status = "deleted"
        db.commit()
    assert c.get(url).json()["items"] == []
    assert c.get(url + "/summary").json() == {"unread": 0, "latest_id": 0}
    assert c.post("/api/family/selection", json={"ids": [mid, old]}).json()["items"] == []
    del c.headers["X-CSRF-Token"]
    assert c.post(url + "/read", json={"ids": [cursor]}).status_code == 403


def test_no_notice_for_private_day_but_internal_only_visible(context):
    c = context.client
    with context.db() as db:
        db.add(TimelineDay(timeline_date=date(2024, 3, 31), share_allowed=False))
        db.commit()
    upload(context)
    switch(c, "member")
    assert c.get("/api/family/updates").json()["items"] == []
    upload(context, taken="2024-04-03T10:00:00", link_share_allowed=False)
    switch(c, "admin")
    assert c.get("/api/family/updates/summary").json()["unread"] == 1


def test_memories_and_personal_choices(context):
    c = context.client
    a = upload(context, taken="2024-02-29T11:00:00")["media_id"]
    b = upload(context, taken="2024-02-28T11:00:00")["media_id"]
    d = upload(context, taken="2023-12-30T22:00:00")["media_id"]
    switch(c, "viewer")
    c.put(f"/api/media/{b}/favorite")
    url = "/api/family/memories?today=2026-02-28"
    assert c.get(url).json()["items"][0]["id"] == b
    assert c.get("/api/family/memories?today=2026-01-01").json()["items"][0]["id"] == d
    prefs = "/api/family/preferences"
    assert c.patch(prefs, json={"kind": "cover", "month": "2024-02", "media_id": a, "previous_id": None}).is_success
    assert c.get(url + "&year=2024").json()["items"][0]["id"] == a
    assert c.patch(prefs, json={"kind": "hidden_media", "values": [b], "hidden": True}).is_success
    assert c.patch(prefs, json={"kind": "hidden_days", "values": ["2024-02-29"], "hidden": True}).is_success
    assert not c.get(url).json()["items"]
    switch(c, "admin")
    assert c.get(url).json()["items"][0]["id"] == a
    ordered = c.post("/api/family/selection", json={"ids": [b, d, b, a]}).json()
    assert [i["id"] for i in ordered["items"]] == [b,d,a]


def test_recall_changes_merge_between_devices_and_restore_only_reviewed_items(context):
    c = context.client
    url = "/api/family/preferences"
    switch(c, "viewer")
    first = {"kind": "hidden_media", "hidden": True, "values": [10]}
    before = c.get(url).json()
    assert c.patch(url, json=first).is_success
    device_a = c.patch(url, json=first).json()
    assert device_a["hidden_media"] == [10]
    assert c.patch(url, json=dict(first, values=[11, 11])).is_success
    assert c.patch(url, json=dict(first, kind="hidden_profiles", values=[22])).is_success
    assert c.patch(url, json={"kind": "enabled", "value": False}).json()["hidden_media"] == [10, 11]
    restore = dict(first, values=device_a["hidden_media"], hidden=False)
    for _ in range(2):
        updated = c.patch(url, json=restore).json()
        assert updated["hidden_media"] == [11] and updated["hidden_profiles"] == [22] and not updated["enabled"]
    assert c.patch(url, json=dict(first, values=[0])).status_code == 422
    assert c.patch(url, json=dict(first, wrong=[])).status_code == 422
    assert c.patch(url, json=dict(first, kind="hidden_profiles", values=list(range(1, 502)))).status_code == 422
    assert c.get(url).json() == updated
    switch(c, "admin")
    assert c.get(url).json() == before
    del c.headers["X-CSRF-Token"]
    assert c.patch(url, json=first).status_code == 403


def test_recall_cover_conflict_is_limited_to_same_month(context):
    c = context.client
    url = "/api/family/preferences"
    cover = {"kind": "cover", "month": "2025-01", "media_id": 31, "previous_id": None}
    for _ in range(2):
        assert c.patch(url, json=cover).is_success
    assert c.patch(url, json=dict(cover, month="2025-02", media_id=32)).is_success
    assert c.patch(url, json=dict(cover, media_id=33)).status_code == 409
    assert c.get(url).json()["covers"] == {"2025-01": 31, "2025-02": 32}
    assert c.patch(url, json=dict(cover, media_id=33, previous_id=31)).is_success
    assert c.patch(url, json=dict(cover, month="2025-13")).status_code == 422
    assert c.get(url).json()["covers"] == {"2025-01": 33, "2025-02": 32}


def test_family_notes_and_health(context):
    c = context.client
    mid = upload(context)["media_id"]
    url = f"/api/family/media/{mid}/notes"
    assert c.post(url, json={"text":"  "}).status_code == 422
    note = c.post(url, json={"text":"回忆"}).json()
    assert c.get("/api/family/health").json()["complete"] == 1
    switch(c, "member")
    assert c.put(f"{url}/{note['id']}", json={"text":"覆盖"}).status_code == 404
    switch(c, "viewer")
    assert c.get("/api/family/health").status_code == 403
    assert c.get(url).json()["items"][0]["text"] == "回忆"
    assert c.post(url, json={"text":"11"}).status_code == 403
    with context.db() as db:
        db.get(Media, mid).share_allowed = False
        db.commit()
    assert c.get(url).status_code == 404


def test_preview_does_not_publish_and_checks_changes(context):
    c = context.client
    a = upload(context)["media_id"]
    b = upload(context)["media_id"]
    scope = dict(start_date="2024-03-01", end_date="2024-04-01")
    preview = c.post("/api/shares/preview", json=scope).json()
    assert preview["media_count"] == 2 and preview["dynamic"]
    with context.db() as db:
        assert not db.scalar(select(TimelineShare))
    selected = c.post("/api/shares/preview", json={"media_ids":[a,b]}).json()
    assert [i["id"] for i in selected["items"]] == [a,b]
    assert "token" not in preview and not selected["dynamic"]
    upload(context)
    assert c.post("/api/shares", json=dict(scope, preview_revision=preview["revision"])).status_code == 409
    assert c.post("/api/shares", json=dict(media_ids=[a,b], preview_revision=selected["revision"])).is_success


def test_age_range_uses_capture_and_clamps_from_birthday(context):
    from conftest import child
    c = context.client
    cid = child(context)["id"]
    a = upload(context, taken="2021-02-28T00:00:00", children=[cid])["media_id"]
    b = upload(context, taken="2021-03-30T23:59:59", children=[cid])["media_id"]
    upload(context, taken="2021-03-31T00:00:00", children=[cid])
    with context.db() as db:
        db.get(Media, b).timeline_date = date(2026, 5, 4)
        db.commit()
    path = f"/api/timeline?date_basis=capture&child_id={cid}&order=asc&age_months=1&age_span=month"
    assert [item["id"] for item in c.get(path).json()["items"]] == [a, b]
    with context.db() as db:
        db.get(Media, b).time_unknown = True
        db.commit()
    assert [item["id"] for item in c.get(path).json()["items"]] == [a]
    assert c.get(path + "&start=2022-01-01").status_code == 422


def test_share_copy_rechecks_content(context):
    c = context.client
    mid = upload(context)["media_id"]
    sid = c.post("/api/shares", json={"media_ids": [mid]}).json()["id"]
    url = f"/api/shares/{sid}/copy"
    preview = c.post(url + "/preview", json={}).json()
    with context.db() as db:
        db.get(Media, mid).title = "变更"
        db.commit()
    assert c.post(url, json={"preview_revision": preview["revision"]}).status_code == 409
    fresh = c.post(url + "/preview", json={}).json()
    assert c.post(url, json={"preview_revision": fresh["revision"]}).is_success


def test_video_hit_requires_grounded_sample_and_query():
    from app.ai_search import video_hit_seconds

    description = "[0s] 餐桌上摆着蛋糕\n[12.5s] 大家一起吹蜡烛"
    assert video_hit_seconds("吹蜡烛的视频", description, [0, 12.5], 13500) == 12.5
    assert video_hit_seconds("吹蜡烛", description, [0, 10], 13500) is None
    assert video_hit_seconds("吹蜡烛", description, [12.5], 10000) is None
    assert video_hit_seconds("吹蜡烛", "家人们吹蜡烛", [12.5], 13500) is None
    assert video_hit_seconds("切蛋糕", description, [0, 12.5], 13500) is None


def test_years_only_is_permission_aware_and_stack_key_is_stable(context):
    c = context.client
    a = upload(context, taken="2012-01-10T10:00:00")["media_id"]
    b = upload(context, taken="2012-01-10T10:00:05")["media_id"]
    private = upload(context, taken="2005-01-01T00:00:00")["media_id"]
    with context.db() as db:
        db.get(Media, private).share_allowed = False
        for mid in [a, b]:
            media = db.get(Media, mid)
            media.device_model = "Test Camera"
            media.time_source = "exif"
        db.commit()
    assert c.get("/api/timeline?years_only=true").json() == {"years": [2012, 2005]}
    switch(c, "viewer")
    assert c.get("/api/timeline?years_only=true").json() == {"years": [2012]}
    first = c.get("/api/timeline?page_size=1").json()
    second = c.get("/api/timeline", params={"page_size": 1, "cursor": first["next_cursor"]}).json()
    key = first["items"][0]["capture_stack"]
    assert key and second["items"][0]["capture_stack"] == key



def test_live_pair_notifies_once_only_after_both_resources_are_verified(context):
    from app.models import MediaFile
    from conftest import file_payload

    payload = {
        "media_type": "live_photo",
        "files": [file_payload(b"still", "a.heic"), file_payload(b"movie", "a.mov", "live_video")],
    }
    client = context.client
    result = client.post("/api/uploads", json=payload).json()
    assert len(result["tasks"]) == 2
    for index, task in enumerate(result["tasks"]):
        path = f"/api/uploads/{task['id']}"
        assert client.post(path + "/sign?number=1", json={}).is_success
        with context.db() as db:
            file = db.get(MediaFile, task["file_id"])
            context.storage.objects[file.oss_object_key] = b"still" if file.file_role == "original" else b"movie"
        for _ in range(2):
            assert client.post(path + "/complete", json={}).is_success
        with context.db() as db:
            assert db.scalar(select(func.count()).select_from(UploadNotice)) == 2 * index
    assert client.post("/api/uploads", json=payload).json()["duplicate"]
    switch(client, "viewer")
    notices = client.get("/api/family/updates").json()
    assert notices["unread"] == 1
    assert len(notices["items"][0]["files"]) == 2
