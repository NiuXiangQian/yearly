from io import BytesIO

import pytest
from PIL import Image

from app.models import Child, Media
from conftest import add_display_preview, child, upload
from test_folders import folder
from test_profile_shares import avatar_profile
from test_shares import share


def _public_items(client, link):
    response = client.get(link)
    assert response.status_code == 200, response.text
    return {item["id"] for page in response.json()["days"] for item in page["items"]}


def test_batch_scope_keeps_owner_and_profile_filters_as_membership_changes(context):
    client = context.client
    name = "野餐 + 100%"
    profile = child(context)
    administrator_photo = upload(context, [profile["id"]], batch_name=name)["media_id"]
    client.cookies.set("yearly_session", "member")
    client.headers["X-CSRF-Token"] = "csrf-member"
    visible = upload(context, [profile["id"]], batch_name=name, taken=None)["media_id"]
    untagged = upload(context, batch_name=name)["media_id"]
    sibling = upload(context, [profile["id"]], batch_name=name + "补录")["media_id"]
    response = client.post("/api/shares", json={"batch_name": name, "title": "野餐精选",
                                              "profile_ids": [profile["id"]], "hours": 72})
    assert response.status_code == 200, response.text
    record = response.json()
    assert record["scope"] == "batch" and record["batch_name"] == name
    base = f"/api/public/shares/{record['token']}"
    assert _public_items(client, base) == {visible}
    assert "batch_name" not in client.get(base).json()["share"]
    for mid in (administrator_photo, untagged, sibling):
        assert client.get(f"{base}/media/{mid}/url").status_code == 404
    future = upload(context, [profile["id"]], batch_name=name)["media_id"]
    assert _public_items(client, base) == {visible, future}
    client.put(f"/api/media/{visible}", json={"batch_name": "另一批", "child_ids": [profile["id"]]})
    assert _public_items(client, base) == {future}
    assert client.get(f"{base}/media/{visible}/url").status_code == 404

    for scope in ({"media_ids": [future]}, {"start_date": "2024-03-31"}):
        assert client.post("/api/shares", json={"batch_name": name, **scope}).status_code == 422
    assert client.post("/api/shares", json={"batch_name": " "}).status_code == 422
    client.cookies.set("yearly_session", "admin")
    client.headers["X-CSRF-Token"] = "csrf-admin"
    copied = client.post(f"/api/shares/{record['id']}/copy", json={"hours": 24}).json()
    assert copied["batch_name"] == name and copied["profile_ids"] == [profile["id"]]
    assert _public_items(client, f"/api/public/shares/{copied['token']}") == {future}


def test_disabling_batch_links_filters_old_shares_and_keeps_family_access(context):
    client = context.client
    name = "家庭回忆"
    profile = child(context)
    uploaded = upload(context, batch_name=name)
    add_display_preview(context, uploaded)
    mid = uploaded["media_id"]
    other = upload(context)["media_id"]
    parent = folder(context)
    assert client.post("/api/folders/move-media", json={"folder_id": parent["id"], "media_ids": [mid]}).status_code == 200
    assert client.put(f"/api/children/{profile['id']}", json={
        "name": profile["name"], "birthday": profile["birthday"], "avatar_media_id": mid,
    }).status_code == 200
    dated = f"/api/public/shares/{share(context)['token']}"
    avatar = f"/api/public/shares/{share(context, profile_ids=[profile['id']])['token']}/avatar"
    selected = client.post("/api/shares", json={"media_ids": [mid, other]}).json()
    selected_link = f"/api/public/shares/{selected['token']}"
    batch_link = client.post("/api/shares", json={"batch_name": name, "title": "家庭分享"}).json()
    link = f"/api/public/shares/{batch_link['token']}"
    assert _public_items(client, link) == {mid}
    assert client.get(avatar, follow_redirects=False).status_code == 302

    settings = "/api/media-batches/settings"
    query = {"name": name}
    assert client.patch(settings, params=query, json={"share_allowed": False}).status_code == 200
    media = client.get(f"/api/media/{mid}").json()
    assert media["share_allowed"] is True and media["batch_share_allowed"] is False
    for suffix in ("", "/page", "/dates", f"/media/{mid}/url"):
        assert client.get(link + suffix).status_code == 404
    assert client.get(avatar, follow_redirects=False).status_code == 404
    assert _public_items(client, dated) == _public_items(client, selected_link) == {other}
    assert client.get(f"{dated}/media/{mid}/url").status_code == 404
    assert client.post("/api/shares", json={"batch_name": name}).status_code == 422

    client.cookies.set("yearly_session", "member")
    client.headers["X-CSRF-Token"] = "csrf-member"
    assert client.patch(settings, params=query, json={"share_allowed": True}).status_code == 403
    assert client.get(f"/api/media/{mid}").status_code == 200
    summary = client.get("/api/media-batches/detail", params=query).json()
    assert summary["hidden"] is False and summary["shareable_count"] == 0 and summary["photo_count"] == 1
    assert client.get("/api/folders", params={"day": "2024-03-31"}).json()[0]["media_count"] == 1

    client.cookies.set("yearly_session", "admin")
    client.headers["X-CSRF-Token"] = "csrf-admin"
    assert client.patch(settings, params=query, json={"share_allowed": True, "hidden": True}).status_code == 200
    assert client.get(link).status_code == 404
    assert client.patch(settings, params=query, json={"hidden": False}).status_code == 200
    assert _public_items(client, link) == {mid}
    assert _public_items(client, selected_link) == {mid, other}


def test_batch_share_paginates_more_than_two_hundred_media(context):
    with context.db() as db:
        db.add_all([Media(owner_id=1, media_type="photo", batch_name="完整相册", status="active")
                    for _ in range(205)])
        db.commit()
    response = context.client.post("/api/shares", json={"batch_name": "完整相册"})
    assert response.status_code == 200, response.text
    base = f"/api/public/shares/{response.json()['token']}"
    index = context.client.get(base + "/dates").json()
    assert index["total"] == 205 and len(index["dates"]) == 1
    final = context.client.get(base + "/days/" + index["dates"][0], params={"offset": 200}).json()
    assert final["total"] == 205 and len(final["items"]) == 5


def test_batch_cover_for_all_content_combines_profiles_from_shareable_items(context):
    client = context.client
    name = "一起去公园"
    colors = [(25 + i * 20, 51, 199 - i * 10) for i in range(10)]
    people = [avatar_profile(context, f"同行者{i}", color)[0] for i, color in enumerate(colors)]
    no_avatar = child(context, "缺少头像")["id"]
    blocked_id, blocked_avatar = avatar_profile(context, "使用占位", (11, 45, 87))
    pet_color = (27, 28, 29)
    pet = avatar_profile(context, "小狗", pet_color)[0]
    excluded = [(9, 8, 7), (17, 18, 19), (21, 22, 23)]
    admin_only, blocked_item, other_batch = [
        avatar_profile(context, f"非封面人物{i}", color)[0] for i, color in enumerate(excluded)
    ]
    with context.db() as db:
        db.get(Child, people[-1]).status = "archived"
        db.get(Child, pet).profile_type = "pet"
        db.get(Child, no_avatar).theme_color = "#c64897"
        db.get(Child, blocked_id).theme_color = "#4d6194"
        db.get(Media, blocked_avatar).share_allowed = False
        db.commit()
    upload(context, [people[0], admin_only], batch_name=name)
    client.cookies.set("yearly_session", "member")
    client.headers["X-CSRF-Token"] = "csrf-member"
    upload(context, [*people, no_avatar, blocked_id, pet], batch_name=name)
    upload(context, [people[0]], batch_name=name)
    upload(context, [people[0], other_batch], batch_name=name + "补录")
    restricted = upload(context, [people[0], blocked_item], batch_name=name)["media_id"]
    assert client.put(f"/api/media/{restricted}", json={"share_allowed": False, "child_ids": [people[0], blocked_item]}).status_code == 200

    response = client.post("/api/shares", json={"batch_name": name})
    assert response.status_code == 200, response.text
    result = response.json()
    base = f"/api/public/shares/{result['token']}"
    client.cookies.clear()
    assert result["has_avatar"] is True
    assert client.get(base).json()["share"]["has_avatar"] is True
    resource = client.get(base + "/avatar?redirect=false").json()
    assert resource["mime_type"] == "image/png" and resource["url"].endswith(base + "/avatar")
    assert f'<meta property="og:image" content="{resource["url"]}">' in client.get(base + "/page").text
    response = client.get(base + "/avatar")
    assert response.status_code == 200
    with Image.open(BytesIO(response.content)) as cover:
        pixels = {color: count for count, color in cover.getcolors(360 * 360)}
        # Eleven avatars and two placeholders, with one tile per profile.
        assert all(pixels.get(color) == 79 * 79 for color in [*colors, pet_color])
        assert (198, 72, 151) in pixels and (77, 97, 148) in pixels
        assert not pixels.keys() & {*excluded, (11, 45, 87)}


@pytest.mark.parametrize("include_family_member", [False, True])
def test_batch_cover_uses_only_selected_profiles(context, include_family_member):
    client = context.client
    name = "宠物相册"
    pet_color, family_color, companion_color = (48, 80, 112), (120, 85, 47), (150, 35, 210)
    pet = avatar_profile(context, "小狗", pet_color)[0]
    family = avatar_profile(context, "家人", family_color)[0]
    companion = avatar_profile(context, "同行者", companion_color)[0]
    with context.db() as db:
        db.get(Child, pet).profile_type = "pet"
        db.commit()
    photo = upload(context, [pet, family, companion], batch_name=name)["media_id"]

    profile_ids = [pet, family] if include_family_member else [pet]
    response = client.post("/api/shares", json={"batch_name": name, "profile_ids": profile_ids})
    assert response.status_code == 200, response.text
    result = response.json()
    base = f"/api/public/shares/{result['token']}"
    client.cookies.clear()
    assert result["has_avatar"] is True
    assert _public_items(client, base) == {photo}
    response = client.get(base + "/avatar")
    assert response.status_code == 200
    with Image.open(BytesIO(response.content)) as cover:
        colors = {color for _, color in cover.getcolors()}
        expected = {(232, 234, 237), pet_color}
        if include_family_member:
            expected.add(family_color)
        assert colors == expected
