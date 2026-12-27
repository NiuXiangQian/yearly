from uuid import uuid4

from app.models import Media, User
from conftest import file_payload, upload
from test_family_updates import switch


def batch(size):
    return {"id": str(uuid4()), "size": size}


def finish(client, group, completed):
    return client.post(f"/api/family/upload-batches/{group['id']}/finish", json={"completed": completed})


def summary(client, after=0):
    response = client.get("/api/family/updates/summary", params={"after": after})
    assert response.is_success, response.text
    return response.json()


def test_one_delivery_per_confirmation_even_with_same_name_and_multiple_polls(context):
    c = context.client
    with context.db() as db:
        db.get(User, 1).nickname = "糖果的爸爸"
        db.commit()
    group = batch(3)
    a = upload(context, batch_name="相册", upload_batch=group)
    switch(c, "member")
    assert summary(c) == {"unread": 0, "latest_id": 0, "batches": []}
    switch(c, "admin")
    b = upload(context, batch_name="相册", upload_batch=group)
    assert finish(c, group, 3).status_code == 409
    video = file_payload(b"test video", "test.mp4")
    video["mime_type"] = "video/mp4"
    last = upload(context, content=b"test video", files=[video], media_type="video",
                  batch_name="相册", upload_batch=group)
    assert finish(c, group, 3).is_success
    assert c.post("/api/uploads/" + last["tasks"][0]["id"] + "/complete", json={}).is_success
    assert finish(c, group, 3).is_success
    other = batch(1)
    upload(context, batch_name="相册", upload_batch=other)
    assert summary(c)["batches"] == []
    switch(c, "member")
    groups = summary(c)["batches"]
    assert [r["batch_id"] for r in groups] == [group["id"], other["id"]]
    assert groups[0] == dict(batch_id=group["id"], uploader="糖果的爸爸", photos=2,
                             videos=1, last_id=groups[0]["last_id"])
    assert summary(c, groups[0]["last_id"])["batches"] == groups[1:]
    assert summary(c, groups[-1]["last_id"])["batches"] == []
    params = {"batch_id": group["id"], "limit": 2}
    page = c.get("/api/family/updates", params=params).json()
    second = c.get("/api/family/updates", params=dict(params, before=page["next_cursor"])).json()
    assert page["batch"] == second["batch"] == groups[0]
    items = page["items"] + second["items"]
    assert len(items) == 3
    assert {item["upload_batch_total"] for item in items} == {3}
    mixed = c.get("/api/family/updates").json()["items"]
    assert [item["upload_batch_total"] for item in mixed] == [1, 3, 3, 3]
    assert {item["id"] for item in items} == {item["media_id"] for item in [a, b, last]}
    assert all(item["upload_batch_id"] == group["id"] for item in items)
    assert c.post("/api/family/updates/read", json={"ids": [items[0]["notice_id"]]}).is_success
    assert summary(c)["unread"] == 3 and summary(c)["batches"][0]["photos"] == 2
    assert c.get("/api/family/updates", params={"batch_id": str(uuid4())}).json()["items"] == []


def test_skipped_or_cancelled_items_close_once_and_visibility_is_rechecked(context):
    c = context.client
    group = batch(4)
    first = upload(context, content=b"same", upload_batch=group)
    assert upload(context, content=b"same", upload_batch=group)["duplicate"]
    upload(context, share_allowed=False, upload_batch=group)
    switch(c, "member")
    assert not summary(c)["batches"]
    assert finish(c, group, 2).status_code == 404
    switch(c, "admin")
    assert finish(c, group, 2).is_success
    assert finish(c, group, 2).is_success
    switch(c, "viewer")
    assert summary(c)["batches"][0]["photos"] == 1
    assert c.get("/api/family/updates").json()["items"][0]["upload_batch_total"] == 1
    with context.db() as db:
        db.get(Media, first["media_id"]).share_allowed = False
        db.commit()
    assert summary(c)["batches"] == []
    assert c.get("/api/family/updates", params={"batch_id": group["id"]}).json()["items"] == []


def test_bad_or_reused_group_does_not_admit_other_uploads(context):
    c = context.client
    group = batch(2)
    upload(context, upload_batch=group)
    def create(group):
        return c.post("/api/uploads", json={"media_type": "photo", "files": [file_payload(uuid4().bytes)], "upload_batch": group})
    assert create(dict(group, size=3)).status_code == 409
    assert create(dict(group, size=0)).status_code == 422
    switch(c, "member")
    assert create(group).status_code == 409
    switch(c, "admin")
    upload(context, upload_batch=group)
    assert create(group).status_code == 409


def test_temporarily_hidden_last_photo_does_not_realert_a_delivered_batch(context):
    group = batch(2)
    upload(context, upload_batch=group)
    last = upload(context, upload_batch=group)["media_id"]
    with context.db() as db:
        db.get(Media, last).share_allowed = False
        db.commit()
    switch(context.client, "viewer")
    delivered = summary(context.client)["batches"]
    assert len(delivered) == 1 and delivered[0]["photos"] == 1
    with context.db() as db:
        db.get(Media, last).share_allowed = True
        db.commit()
    assert summary(context.client, delivered[0]["last_id"])["batches"] == []
    assert summary(context.client)["batches"][0]["photos"] == 2


def test_family_title_uses_only_an_unambiguous_child_and_respects_custom_nicknames(context):
    c = context.client
    kid = c.post("/api/children", json={"name": "小朋友", "nickname": "糖果", "profile_type": "child", "birthday": "2022-01-01"})
    assert kid.is_success
    parent = c.post("/api/children", json={"name": "家长", "profile_type": "person", "relationship": "爸爸"})
    assert parent.is_success
    with context.db() as db:
        db.get(User, 1).family_profile_id = parent.json()["id"]
        db.commit()
    upload(context)
    switch(c, "viewer")
    assert summary(c)["batches"][0]["uploader"] == "糖果的爸爸"
    assert c.get("/api/family/updates").json()["items"][0]["owner_name"] == "糖果的爸爸"
    with context.db() as db:
        db.get(User, 1).nickname = "爸爸"
        db.commit()
    assert summary(c)["batches"][0]["uploader"] == "糖果的爸爸"
    switch(c, "admin")
    assert c.post("/api/children", json={"name": "妹妹", "profile_type": "person", "relationship": "孩子"}).is_success
    switch(c, "viewer")
    assert summary(c)["batches"][0]["uploader"] == "爸爸"
    with context.db() as db:
        db.get(User, 1).nickname = "糖果的爸爸"
        db.commit()
    assert summary(c)["batches"][0]["uploader"] == "糖果的爸爸"


def test_large_batch_total_survives_pagination_and_marking_everything_read(context):
    c = context.client
    group = batch(42)
    for _ in range(42):
        upload(context, upload_batch=group)
    switch(c, "member")
    target = {"batch_id": group["id"]}
    page = c.get("/api/family/updates", params=target).json()
    assert len(page["items"]) == 40 and page["batch"]["photos"] == 42
    assert summary(c)["batches"] == [page["batch"]]
    rest = c.get("/api/family/updates", params=dict(target, before=page["next_cursor"])).json()
    assert len(rest["items"]) == 2 and rest["batch"]["photos"] == 42
    ids = [row["notice_id"] for row in page["items"] + rest["items"]]
    assert c.post("/api/family/updates/read", json={"ids": ids[:40]}).is_success
    remaining = c.get("/api/family/updates?unread_only=true").json()
    assert len(remaining["items"]) == 2
    assert all(row["upload_batch_total"] == 42 for row in remaining["items"])
    assert c.post("/api/family/updates/read", json={"ids": ids}).is_success
    assert summary(c)["batches"] == []
    assert c.get("/api/family/updates", params=target).json()["batch"]["photos"] == 42
