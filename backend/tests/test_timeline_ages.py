from datetime import date, datetime, timedelta

import pytest

from app.models import Child, Event, Media, MediaChild, MediaFavorite


DAY = date(2026, 12, 24)
BORN = date(2026, 4, 12)


def media(db, taken, *children, **fields):
    row = Media(
        owner_id=1, media_type=fields.pop("media_type", "photo"), status="active",
        taken_at_local=taken, timeline_date=DAY, **fields,
    )
    db.add(row)
    db.flush()
    db.add_all(MediaChild(media_id=row.id, child_id=child.id) for child in children)
    return row


def timeline(context, **params):
    response = context.client.get("/api/timeline", params={"include_day_ages": True, **params})
    assert response.status_code == 200, response.text
    return response.json()


def test_favorite_ages_only_include_children_in_the_dated_section(context):
    with context.db() as db:
        child = Child(name="禾禾", birthday=BORN)
        db.add(child)
        db.flush()
        start = datetime(2026, 12, 24, 9)
        pinned = media(db, start, child)
        rows = [pinned, media(db, start + timedelta(hours=1)), media(db, start + timedelta(hours=2))]
        db.add_all(MediaFavorite(user_id=1, media_id=item.id) for item in rows)
        db.commit()
    path = f"/api/media/{pinned.id}/favorite/pin"
    assert context.client.put(path).status_code == 200
    page = timeline(context, favorites_only=True, page_size=2)
    assert page["split_day_ages"] == {DAY.isoformat(): []}
    assert context.client.delete(path).status_code == 200
    page = timeline(context, favorites_only=True, page_size=2)
    assert page["split_day_ages"] == {DAY.isoformat(): [{"name": "禾禾", "age": "8 个月 12 天"}]}


@pytest.mark.parametrize("order", ["asc", "desc"])
def test_only_child_is_after_first_forty_and_anchor_can_cut_the_day(context, order):
    with context.db() as db:
        child = Child(name="小禾", nickname="禾禾", birthday=BORN)
        db.add(child)
        db.flush()
        start = datetime(2026, 12, 24, 9)
        for i in range(40):
            media(db, start + timedelta(minutes=i))
        last = media(db, start + timedelta(hours=1 if order == "asc" else -1), child)
        db.commit()
        anchor = last.id
    expected = {DAY.isoformat(): [{"name": "禾禾", "age": "8 个月 12 天"}]}
    first = timeline(context, order=order, media_positions=True)
    assert first["total"] == 41 and len(first["items"]) == 40
    assert all(not item["children"] for item in first["items"])
    assert first["split_day_ages"] == expected
    next_page = timeline(context, order=order, cursor=first["next_cursor"])
    assert next_page["items"][0]["id"] == anchor
    assert next_page["split_day_ages"] == expected
    for before in (True, False):
        page = timeline(context, order=order, before=before, anchor_media_id=anchor)
        assert page["split_day_ages"] == expected
    assert timeline(context, page_size=50)["split_day_ages"] == {}
    assert "split_day_ages" not in context.client.get("/api/timeline").json()


def test_ages_only_use_visible_matching_media(context):
    with context.db() as db:
        child = Child(name="小禾", birthday=BORN, profile_type="person", relationship="孩子")
        sibling = Child(name="小满", birthday=BORN)
        parent = Child(name="妈妈", birthday=BORN, profile_type="person", relationship="妈妈")
        disabled = Child(name="关闭", birthday=BORN, growth_enabled=False)
        pet = Child(name="宠物", birthday=BORN, profile_type="pet")
        hidden = Child(name="隐藏", birthday=BORN)
        unknown = Child(name="未知", birthday=BORN)
        missing = Child(name="没有生日")
        db.add_all([child, sibling, parent, disabled, pet, hidden, unknown, missing])
        db.flush()
        taken = datetime(2026, 4, 12, 12)
        media(db, taken, child, parent, disabled, pet, missing)
        media(db, taken, child, sibling, media_type="live_photo")
        media(db, taken - timedelta(days=1), child, media_type="video")
        media(db, taken, hidden, share_allowed=False)
        media(db, None, unknown, time_unknown=True)
        media(db, taken, parent)
        db.commit()
        cid = child.id
    context.client.cookies.set("yearly_session", "member")
    expected = [{"name": "小禾", "age": "出生前至出生当天"}, {"name": "小满", "age": "出生当天"}]
    assert timeline(context, page_size=1)["split_day_ages"] == {DAY.isoformat(): expected}
    assert timeline(context, page_size=1, child_id=cid)["split_day_ages"] == {DAY.isoformat(): expected}
    assert timeline(context, page_size=1, media_type="photo")["split_day_ages"] == {
        DAY.isoformat(): [{"name": "小禾", "age": "出生当天"}]
    }
    context.client.cookies.set("yearly_session", "admin")
    assert timeline(context, page_size=1)["split_day_ages"][DAY.isoformat()][-1]["name"] == "隐藏"


def test_both_boundaries_and_favorite_scope(context):
    with context.db() as db:
        child = Child(name="宝宝", birthday=BORN)
        db.add(child)
        db.flush()
        for i in range(2):
            day = DAY - timedelta(days=i)
            for hour in range(3):
                children = (child,) if hour == 1 else ()
                row = media(db, datetime(day.year, day.month, day.day, hour), *children)
                row.timeline_date = day
                if not children:
                    db.add(MediaFavorite(user_id=1, media_id=row.id))
        db.commit()
    first = timeline(context, page_size=2)
    middle = timeline(context, page_size=2, cursor=first["next_cursor"])
    assert all(not item["children"] for item in middle["items"])
    assert middle["split_day_ages"] == {
        "2026-12-24": [{"name": "宝宝", "age": "8 个月 12 天"}],
        "2026-12-23": [{"name": "宝宝", "age": "8 个月 11 天"}],
    }
    favorites = timeline(context, page_size=1, favorites_only=True)
    assert favorites["split_day_ages"] == {"2026-12-24": []}


def test_upload_day_and_empty_media_page_do_not_use_diary_or_upload_date_as_age(context):
    with context.db() as db:
        child = Child(name="宝宝", birthday=BORN)
        db.add(child)
        db.flush()
        uploaded = datetime(2026, 12, 23, 20)
        media(db, datetime(2026, 4, 12, 1), child, created_at=uploaded)
        media(db, datetime(2026, 4, 12, 2), created_at=uploaded + timedelta(hours=1))
        db.add(Event(title="日记", start_at=datetime(2026, 12, 24, 23), created_by=1))
        db.commit()
    expected = {DAY.isoformat(): [{"name": "宝宝", "age": "出生当天"}]}
    first = timeline(context, page_size=1)
    assert first["items"][0]["kind"] == "event"
    assert first["split_day_ages"] == expected
    uploads = timeline(context, date_basis="upload", timezone_offset_minutes=480, page_size=1)
    assert uploads["items"][0]["children"] == []
    assert uploads["split_day_ages"] == expected
