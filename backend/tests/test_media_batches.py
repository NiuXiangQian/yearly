from conftest import file_payload, upload
from test_folders import folder
from test_shares import share


def test_batch_search_counts_archive_dates_and_exact_media_page(context):
    client = context.client
    name = "秋游 + 100%"
    location = {"batch_name": name}
    photo = upload(context, **location)["media_id"]
    video = upload(context, content=b"video", files=[file_payload(b"video", "trip.mp4")],
                   media_type="video", timeline_date="2024-04-02", **location)["media_id"]
    live = upload(context, content=b"live", files=[file_payload(b"live", "trip.heic"),
                  file_payload(b"live", "trip.mov", "live_video")],
                  media_type="live_photo", taken=None, **location)["media_id"]
    deleted = upload(context, timeline_date="2024-05-01", **location)["media_id"]
    avatar = upload(context, purpose="avatar", **location)["media_id"]
    client.delete(f"/api/media/{deleted}")
    upload(context, batch_name=name + " 后记", timeline_date="2024-05-01")
    upload(context)

    response = client.get("/api/media-batches", params={"q": "+ 100%", "page_size": 1, "page": 2})
    assert response.status_code == 200, response.text
    assert response.json()["total"] == 2
    batch, = response.json()["items"]
    assert batch == {
        "name": name, "photo_count": 2, "video_count": 1,
        "first_archive_date": "2024-03-31", "last_archive_date": "2024-04-02",
        "undated_count": 1, "last_uploaded_at": batch["last_uploaded_at"],
        "hidden": False, "share_allowed": True, "note": "",
    }
    assert "T" in batch["last_uploaded_at"]
    assert client.get("/api/media-batches/detail", params={"name": name}).json() == {**batch, "shareable_count": 3}
    members = client.get("/api/media", params=location).json()
    assert members["total"] == 3
    assert {row["id"] for row in members["items"]} == {photo, video, live}
    assert avatar not in {row["id"] for row in members["items"]}
    assert client.get("/api/media-batches", params={"q": "_"}).json()["total"] == 0


def test_timeline_filters_the_named_batch_across_folders_and_pages(context):
    client = context.client
    name = "秋游 + 100%"
    parent = folder(context)
    photo = upload(context, batch_name=name, folder_id=parent["id"])["media_id"]
    video = upload(context, content=b"trip video", files=[file_payload(b"trip video", "trip.mp4")],
                   media_type="video", timeline_date="2024-04-02", batch_name=name)["media_id"]
    upload(context, batch_name=name + " 后记", timeline_date="2024-04-03")
    assert client.post("/api/events", json={"title": name, "start_at": "2024-04-02T10:00:00"}).status_code == 200

    params = {"batch_name": name, "group_folders": True, "page_size": 1, "media_positions": True, "include_dates": True}
    response = client.get("/api/timeline", params=params)
    assert response.status_code == 200, response.text
    first = response.json()
    assert first["total"] == 2
    assert first["dates"] == ["2024-03-31", "2024-04-02"]
    item, = first["items"]
    assert (item["kind"], item["id"]) == ("media", video)
    assert item["media_position"] == {"index": 1, "total": 2, "day_index": 1, "day_total": 1}
    assert first["next_cursor"]

    second = client.get("/api/timeline", params={**params, "cursor": first["next_cursor"]}).json()
    item, = second["items"]
    assert (item["kind"], item["id"]) == ("media", photo)
    assert item["media_position"]["index"] == 2
    assert second["next_cursor"] is None

    filtered = client.get("/api/timeline", params={**params, "start": "2024-04-01T00:00:00", "media_type": "video"}).json()
    assert filtered["total"] == 1 and filtered["dates"] == ["2024-04-02"]
    empty = client.get("/api/timeline", params={**params, "media_type": "live_photo"}).json()
    assert empty["total"] == 0 and empty["dates"] == []
    uploaded = client.get("/api/timeline", params={"batch_name": name, "date_basis": "upload"}).json()
    assert {item["id"] for item in uploaded["items"]} == {photo, video}
    assert all(item["uploaded_at"] for item in uploaded["items"])


def test_batch_visibility_applies_to_members_existing_shares_and_future_additions(context):
    client = context.client
    settings = "/api/media-batches/settings"
    name = {"name": "家庭聚会"}
    member = {"cookies": {"yearly_session": "member"}, "headers": {"X-CSRF-Token": "csrf-member"}}
    batch = {"batch_name": "家庭聚会"}
    media = upload(context, content=b"private-trip", **batch)
    mid = media["media_id"]
    file_id = media["tasks"][0]["file_id"]
    separately_locked = upload(context, **batch)["media_id"]
    public_photo = upload(context)["media_id"]
    client.put(f"/api/media/{separately_locked}", json={"share_allowed": False})
    shared = share(context)
    selected = client.post("/api/shares", json={"media_ids": [mid], "hours": 24}).json()
    public = f"/api/public/shares/{shared['token']}"
    public_selected = f"/api/public/shares/{selected['token']}"
    public_preview = f"{public}/media/{mid}/url"
    assert client.get(public_preview).status_code == 200
    assert client.get("/api/media-batches/detail", params=name, **member).json()["photo_count"] == 1
    assert client.patch(settings, params=name, json={"hidden": True}, **member).status_code == 403

    response = client.patch(settings, params=name, json={"hidden": True, "note": "  家中留存  "})
    assert response.status_code == 200, response.text
    assert client.get("/api/media-batches", params={"visibility": "visible"}).json()["total"] == 0
    assert client.get("/api/media-batches", params={"visibility": "hidden"}).json()["items"][0]["note"] == "家中留存"
    admin_media = client.get(f"/api/media/{mid}").json()
    assert admin_media["batch_hidden"] is True and admin_media["share_allowed"] is True
    assert client.get("/api/media-batches", **member).json()["total"] == 0
    assert client.get("/api/media-batches/detail", params=name, **member).status_code == 404
    assert client.get("/api/media", params=batch, **member).json()["total"] == 0
    timeline_query = {**batch, "include_dates": True}
    assert client.get("/api/timeline", params={**timeline_query, "restriction": "admin_only"}).json()["total"] == 2
    member_page = client.get("/api/timeline", params=timeline_query, **member).json()
    assert member_page["total"] == 0 and member_page["dates"] == []
    assert client.get(f"/api/media/{mid}/files/{file_id}/url?purpose=original", **member).status_code == 404
    assert client.get(public_preview).status_code == 404
    assert client.get(f"{public}/media/{public_photo}/url").status_code == 200
    assert client.get(f"{public_selected}/media/{mid}/url").status_code == 404
    assert client.post("/api/shares", json={"media_ids": [mid]}).status_code == 422
    assert client.post("/api/uploads", json={"media_type": "photo", "files": [file_payload(b"private-trip")]},
                       **member).status_code == 409
    assert client.get("/api/audit-logs", params={"resource_type": "media_batch_setting"}).json()["total"] == 1

    future = upload(context, **batch)["media_id"]
    assert client.get(f"/api/media/{future}", **member).status_code == 404
    assert client.patch(settings, params=name, json={"hidden": False}).status_code == 200
    assert client.get("/api/media", params=batch, **member).json()["total"] == 2
    assert client.get(f"/api/media/{separately_locked}", **member).status_code == 404
    assert client.get(public_preview).status_code == 200
    assert client.get("/api/media-batches/detail", params=name, **member).json()["note"] == "家中留存"


def test_batch_archive_date_moves_current_media_and_preserves_capture_dates(context):
    client = context.client
    settings = "/api/media-batches/settings"
    name = {"name": "同年回忆"}
    mid = upload(context, batch_name=name["name"])["media_id"]
    unknown = upload(context, batch_name=name["name"], taken=None)["media_id"]
    parent = folder(context)
    assert client.post("/api/folders/move-media", json={"folder_id": parent["id"], "media_ids": [mid]}).status_code == 200

    assert client.patch(settings, params=name, json={}).status_code == 422
    assert client.patch(settings, params=name, json={"note": "长" * 501}).status_code == 422
    assert client.patch(settings, params={"name": "不存在"}, json={"hidden": True}).status_code == 404
    assert client.patch(settings, params=name, json={"timeline_date": "2024-04-05"}).status_code == 200
    updated = client.get(f"/api/media/{mid}").json()
    assert updated["timeline_date"] == "2024-04-05" and updated["folder_id"] is None
    assert updated["taken_at_local"].startswith("2024-03-31")
    assert client.get(f"/api/media/{unknown}").json()["timeline_date"] == "2024-04-05"
    assert client.patch(settings, params=name, json={"timeline_date": None}).status_code == 200
    summary = client.get("/api/media-batches/detail", params=name).json()
    assert summary["first_archive_date"] == summary["last_archive_date"] == "2024-03-31"
    assert summary["undated_count"] == 1
