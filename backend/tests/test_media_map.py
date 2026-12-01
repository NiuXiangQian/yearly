from datetime import date

from app.capture_geography import PlaceTerm, capture_place
from app.map_geography import administrative_place, geographic_bounds
from app.models import Child, Media, MediaChild, MediaFile, TimelineDay, TimelineFolder


def add_media(db, title, latitude, longitude, **fields):
    item = Media(
        owner_id=fields.pop("owner_id", 1), title=title, latitude=latitude, longitude=longitude,
        status=fields.pop("status", "active"), media_type=fields.pop("media_type", "photo"),
        timeline_date=fields.pop("timeline_date", date(2026, 5, 1)), **fields,
    )
    db.add(item)
    db.flush()
    return item.id


def test_map_filters_permission_and_matching_clusters(context):
    with context.db() as db:
        child = Child(name="安安")
        db.add(child)
        db.add(TimelineDay(timeline_date=date(2026, 7, 2), share_allowed=False))
        folder = TimelineFolder(name="仅家庭管理员", timeline_date=date(2026, 5, 1), share_allowed=False)
        db.add(folder)
        db.flush()
        hz = add_media(db, "杭州西湖", 30.241, 120.148, location_name="西湖")
        db.add(MediaChild(media_id=hz, child_id=child.id))
        add_media(db, "拙政园", 31.324, 120.629, media_type="live_photo")
        add_media(db, "上海外滩", 31.239, 121.49, media_type="video", owner_id=2)
        add_media(db, "金门公园", 37.7726, -122.4602, timeline_date=date(2025, 5, 1))
        add_media(db, "仅有地点名", None, None, location_name="家里")
        add_media(db, "经度未知", 30.3, None)
        add_media(db, "0 度是有效值", 0, 0)
        add_media(db, "隐藏照片", 30.241, 120.148, share_allowed=False)
        add_media(db, "隐藏日期", 30.241, 120.148, timeline_date=date(2026, 7, 2))
        add_media(db, "隐藏文件夹", 30.241, 120.148, folder_id=folder.id)
        add_media(db, "回收站", 30.241, 120.148, status="deleted")
        add_media(db, "头像", 30.241, 120.148, purpose="avatar")
        child_id = child.id
        db.commit()

    client = context.client
    admin = client.get("/api/media/map")
    assert admin.status_code == 200, admin.text
    assert admin.json()["located_total"] == 8
    hidden = client.get("/api/media/map", params={"restriction": "admin_only"}).json()
    assert hidden["located_total"] == 3 and hidden["unlocated_total"] == 0
    items = client.get("/api/media/map/items", params={"restriction": "sharing_blocked"}).json()
    assert {item["title"] for item in items["items"]} == {"隐藏照片", "隐藏日期", "隐藏文件夹"}

    client.cookies.set("yearly_session", "viewer")
    assert client.get("/api/media/map", params={"restriction": "admin_only"}).json()["groups"] == []
    overview = client.get("/api/media/map")
    assert overview.status_code == 200, overview.text
    data = overview.json()
    assert data["level"] == "country"
    assert data["located_total"] == 5
    assert data["unlocated_total"] == 2
    groups = {group["name"]: group for group in data["groups"]}
    assert groups["中国"]["count"] == 3
    assert groups["中国"]["next_level"] == "region"
    assert groups["美国"]["next_level"] == "local"

    response = client.get("/api/media/map/items", params={
        "group": groups["中国"]["id"], "level": "country", "page_size": 2,
    })
    assert response.status_code == 200, response.text
    assert response.json()["total"] == 3 and len(response.json()["items"]) == 2
    second = client.get("/api/media/map/items", params={
        "group": groups["中国"]["id"], "level": "country", "page_size": 2, "page": 2,
    }).json()
    assert len(second["items"]) == 1
    assert {item["title"] for item in [*response.json()["items"], *second["items"]]} == {"杭州西湖", "拙政园", "上海外滩"}

    area = {"south": 30, "north": 32, "west": 119, "east": 123, "level": "region"}
    provinces = client.get("/api/media/map", params=area).json()
    assert {group["name"] for group in provinces["groups"]} == {"浙江省", "江苏省", "上海市"}
    assert provinces["unlocated_total"] is None

    filtered = client.get("/api/media/map", params={
        **area, "owner_id": 1, "child_id": child_id, "media_type": "photo",
        "start": "2026-05-01", "end": "2026-05-02",
    }).json()
    assert filtered["located_total"] == 1
    assert filtered["groups"][0]["name"] == "浙江省"

    unlocated = client.get("/api/media/map/items", params={"scope": "unlocated"}).json()
    assert unlocated["total"] == 2
    assert {item["title"] for item in unlocated["items"]} == {"经度未知", "仅有地点名"}
    client.cookies.clear()
    assert client.get("/api/media/map").status_code == 401


def test_map_wraps_date_line_and_matches_local_bucket(context):
    with context.db() as db:
        add_media(db, "日期线东侧", 11, 179.99)
        add_media(db, "日期线西侧", 11.002, -179.99)
        add_media(db, "日期线", 11.003, 180)
        add_media(db, "范围外", 11, 0)
        db.commit()
    client = context.client
    area = {"south": 10.99, "north": 11.03, "west": 179.8, "east": -179.8}
    response = client.get("/api/media/map", params=area)
    assert response.status_code == 200, response.text
    data = response.json()
    assert data["bounds"]["west"] == 179.99 and data["bounds"]["east"] == -179.99
    assert data["located_total"] == 3 and data["level"] == "local"
    for group in data["groups"]:
        items = client.get("/api/media/map/items", params={**area, "group": group["id"], "level": "local"})
        assert items.json()["total"] == group["count"]
        assert abs(group["longitude"]) >= 179.99
    assert client.get("/api/media/map", params={"west": 10}).status_code == 422
    assert client.get("/api/media/map", params={**area, "north": 0}).status_code == 422
    assert client.get("/api/media/map/items", params={"group": data["groups"][0]["id"]}).status_code == 422


def test_offline_boundary_data_and_bounds():
    assert administrative_place(30.241, 120.148, "region")[1] == "浙江省"
    assert administrative_place(37.7726, -122.4602, "country")[1] == "美国"
    assert administrative_place(0, 0, "country") is None
    assert geographic_bounds([(1, 180), (2, -180)]) == {"south": 1, "north": 2, "west": -180, "east": -180}


def test_local_landmarks_and_aliases_are_resolved_from_the_bundled_map():
    unrelated = (35.65858, 139.74543)
    for name, point in (
        ("祈年殿", (39.8822, 116.4066)),
        ("浅草", (35.7110, 139.7967)),
        ("埃菲尔铁塔", (48.85826, 2.29450)),
    ):
        term = PlaceTerm.from_name(name)
        assert term.at_coordinate(point, capture_place(*point))
        assert not term.at_coordinate(unrelated, capture_place(*unrelated))


def test_map_stacks_use_visible_originals_and_anchor_to_a_real_photo(context, monkeypatch):
    def original(db, media_id, status="complete"):
        file = MediaFile(
            media_id=media_id, file_role="original", oss_bucket="fixture",
            oss_object_key=f"fixture/{media_id}", original_filename="photo.jpg",
            mime_type="image/jpeg", file_size=10, sha256="0" * 64, crc64="0", upload_status=status,
        )
        db.add(file)
        db.flush()
        return file.id

    with context.db() as db:
        public_media = add_media(db, "西湖", 30.241, 120.148)
        public_file = original(db, public_media)
        another_media = add_media(db, "西湖夜景", 30.241, 120.148)
        another_file = original(db, another_media)
        original(db, add_media(db, "郊游", 30.303, 120.243))
        original(db, add_media(db, "隐藏照片", 30.241, 120.148, share_allowed=False))
        original(db, add_media(db, "等待西湖原件", 30.241, 120.148), status="pending")
        original(db, add_media(db, "等待原件", 31.324, 120.629), status="pending")
        for index in range(4):
            original(db, add_media(db, f"上海影像{index}", 31.239, 121.49))
        db.commit()

    client = context.client
    client.cookies.set("yearly_session", "viewer")
    area = {"south": 30, "north": 32, "west": 119, "east": 123, "level": "region"}
    result = client.get("/api/media/map", params={**area, "include_covers": True})
    assert result.status_code == 200, result.text
    groups = {group["name"]: group for group in result.json()["groups"]}
    zhejiang = groups["浙江省"]
    assert (zhejiang["latitude"], zhejiang["longitude"]) == (30.241, 120.148)
    assert zhejiang["count"] == 4
    assert {item["title"] for item in zhejiang["covers"]} == {"西湖", "西湖夜景", "郊游"}
    assert {item["media_id"]: item["file_id"] for item in zhejiang["covers"] if item["title"].startswith("西湖")} == {
        public_media: public_file, another_media: another_file,
    }
    assert all("cover_coordinates" not in group for group in groups.values())
    assert groups["江苏省"]["covers"] == []
    assert groups["上海市"]["count"] == 4 and len(groups["上海市"]["covers"]) == 3
    album = client.get("/api/media/map/items", params={**area, "group": zhejiang["id"], "page_size": 2}).json()
    assert album["total"] == 4 and len(album["items"]) == 2

    result = client.get("/api/media/map", params=area)
    assert all("covers" not in group for group in result.json()["groups"])
    monkeypatch.setattr("app.media_map.MAX_COVER_GROUPS", 2)
    result = client.get("/api/media/map", params={**area, "include_covers": True})
    assert len(result.json()["groups"]) == 3
    assert all("covers" not in group for group in result.json()["groups"])


def test_dense_street_map_keeps_preview_covers(context):
    with context.db() as db:
        for index in range(30):
            latitude = 39.85 + (index // 5) * 0.002
            longitude = 116.43 + (index % 5) * 0.002
            media_id = add_media(db, f"街区照片{index}", latitude, longitude)
            db.add(MediaFile(
                media_id=media_id, file_role="original", oss_bucket="fixture",
                oss_object_key=f"fixture/{media_id}", original_filename="photo.jpg",
                mime_type="image/jpeg", file_size=10, sha256="0" * 64, crc64="0", upload_status="complete",
            ))
        db.commit()

    area = {"south": 39.849, "north": 39.861, "west": 116.429, "east": 116.44}
    response = context.client.get("/api/media/map", params={**area, "include_covers": True})
    assert response.status_code == 200, response.text
    result = response.json()
    assert result["level"] == "local"
    assert result["located_total"] == len(result["groups"]) == 30
    assert all(len(group["covers"]) == 1 for group in result["groups"][:24])
    assert all("covers" not in group for group in result["groups"][24:])
