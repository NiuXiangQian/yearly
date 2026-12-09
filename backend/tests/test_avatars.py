from uuid import uuid4

from app.models import MediaFile
from conftest import child, upload, file_payload


def test_independent_avatar_can_be_saved_replaced_and_cleared_without_timeline_entry(
    context,
):
    avatar = upload(context, purpose="avatar", content=b"avatar-image")["media_id"]
    ordinary = upload(context, content=b"avatar-image")["media_id"]
    assert avatar != ordinary
    assert upload(context, purpose="avatar", content=b"avatar-image")["duplicate"]
    c = context.client.post(
        "/api/children",
        json={
            "name": "宝宝",
            "birthday": "2024-03-31",
            "avatar_media_id": avatar,
        },
    ).json()
    assert c["avatar_media_id"] == avatar
    media = context.client.get(f"/api/media/{avatar}").json()
    assert media["purpose"] == "avatar"
    fid = media["files"][0]["id"]
    assert (
        context.client.get(
            f"/api/media/{avatar}/files/{fid}/url?purpose=thumbnail"
        ).status_code
        == 200
    )
    assert context.client.get("/api/stats").json()["media"] == 1
    assert [m["id"] for m in context.client.get("/api/media").json()["items"]] == [
        ordinary
    ]
    assert [
        m["id"]
        for m in context.client.get("/api/timeline?group_folders=true").json()["items"]
    ] == [ordinary]
    c["avatar_media_id"] = ordinary
    assert (
        context.client.put(f"/api/children/{c['id']}", json=c).json()["avatar_media_id"]
        == ordinary
    )
    c["avatar_media_id"] = None
    assert (
        context.client.put(f"/api/children/{c['id']}", json=c).json()["avatar_media_id"]
        is None
    )
    manifest = context.client.get("/api/export/manifest").json()
    assert any(
        m["id"] == avatar and m["purpose"] == "avatar"
        for m in manifest["tables"]["media"]
    )
    assert any(f["media_id"] == avatar for f in manifest["tables"]["media_file"])


def test_avatar_upload_validation_and_permissions(context):
    base = {"purpose": "avatar", "media_type": "photo", "files": [file_payload()]}
    oversized = {**file_payload(), "file_size": 1024 * 1024 + 1}
    for changes in (
        {"files": [oversized]},
        {"media_type": "video"},
        {"folder_id": 1},
        {"child_ids": [1]},
    ):
        assert (
            context.client.post("/api/uploads", json={**base, **changes}).status_code
            == 422
        )
    context.client.cookies.set("yearly_session", "viewer")
    context.client.headers["X-CSRF-Token"] = "csrf-viewer"
    assert context.client.post("/api/uploads", json=base).status_code == 403


def test_video_cannot_be_used_as_child_avatar(context):
    video = upload(context, media_type="video", files=[file_payload(name="clip.mp4")])[
        "media_id"
    ]
    c = child(context)
    c["avatar_media_id"] = video
    assert context.client.put(f"/api/children/{c['id']}", json=c).status_code == 422


def test_linked_accounts_can_only_change_their_own_family_avatar(context):
    client = context.client
    member = child(context, name="成员")
    viewer = child(context, name="访客")
    other = child(context, name="其他家人")
    memory = upload(context)["media_id"]
    pending = client.post("/api/uploads", json={"media_type": "photo", "files": [file_payload()]}).json()
    for uid, role, profile in ((2, "member", member), (3, "viewer", viewer)):
        assert client.put(f"/api/users/{uid}", json={
            "username": role, "role": role, "active": True, "family_profile_id": profile["id"],
        }).status_code == 200

    for role, profile in (("member", member), ("viewer", viewer)):
        client.cookies.set("yearly_session", role)
        client.headers["X-CSRF-Token"] = f"csrf-{role}"
        path = f"/api/children/{profile['id']}/avatar"
        assert client.put(f"/api/children/{profile['id']}", json={**profile, "nickname": "越权"}).status_code == 403
        assert client.put(path, json={"avatar_media_id": None, "nickname": "越权"}).status_code == 422
        assert client.put(path, json={"avatar_media_id": memory}).status_code == 422
        assert client.put(f"/api/children/{other['id']}/avatar", json={"avatar_media_id": None}).status_code == 403
        assert client.put(path, json={"avatar_media_id": None}, headers={"X-CSRF-Token": "wrong"}).status_code == 403

        content = f"new-{role}-avatar".encode()
        payload = {"media_type": "photo", "purpose": "avatar", "files": [file_payload(content)]}
        if role == "viewer":
            assert client.post("/api/uploads", json={**payload, "purpose": "memory"}).status_code == 403
            assert client.post("/api/uploads", json={**payload, "title": "extra"}).status_code == 403
            assert client.get("/api/uploads").status_code == 403
            assert client.post(f"/api/uploads/{pending['tasks'][0]['id']}/sign?number=1").status_code == 403

        key = {"Idempotency-Key": str(uuid4())}
        created = client.post("/api/uploads", json=payload, headers=key)
        assert created.status_code == 200, created.text
        result = created.json()
        task = result["tasks"][0]
        retry = client.post("/api/uploads", json=payload, headers=key).json()
        assert retry["media_id"] == result["media_id"]
        assert retry["tasks"][0]["id"] == task["id"]
        avatar = {"avatar_media_id": result["media_id"]}
        assert client.put(path, json=avatar).status_code == 404
        assert client.get(f"/api/uploads/{task['id']}").json()["status"] == "pending"
        assert client.post(f"/api/uploads/{task['id']}/sign?number=1").status_code == 200
        with context.db() as db:
            object_key = db.get(MediaFile, task["file_id"]).oss_object_key
        context.storage.objects[object_key] = content
        assert client.post(f"/api/uploads/{task['id']}/complete").status_code == 200
        response = client.put(path, json=avatar)
        assert response.status_code == 200, response.text
        updated = response.json()
        assert updated["avatar_media_id"] == result["media_id"]
        assert updated["name"] == profile["name"] and updated["owner_id"] == profile["owner_id"]
        assert updated["can_edit"] is False
        audit = client.get(f"/api/audit-logs?resource_type=child&resource_id={profile['id']}").json()["items"]
        assert audit[0]["changes"] == {"avatar_media_id": {"before": None, "after": result["media_id"]}}
        assert client.put(path, json={"avatar_media_id": None}).json()["avatar_media_id"] is None

    client.cookies.set("yearly_session", "admin")
    client.headers["X-CSRF-Token"] = "csrf-admin"
    assert client.put("/api/users/3", json={
        "username": "viewer", "role": "viewer", "active": True, "family_profile_id": other["id"],
    }).status_code == 200
    client.cookies.set("yearly_session", "viewer")
    client.headers["X-CSRF-Token"] = "csrf-viewer"
    assert client.put(path, json={"avatar_media_id": None}).status_code == 403
