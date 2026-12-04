import json
from datetime import datetime

import httpx
import pytest

from app import ai_search
from app.config import settings
from app.models import Child, Event, EventChild, Media, MediaChild, MediaSearchIndex
from conftest import child


@pytest.fixture
def openai(monkeypatch):
    monkeypatch.setattr(settings(), "ai_search_enabled", True)
    monkeypatch.setattr(settings(), "openai_api_key", "test-key")
    prompts, replies = [], []

    def respond(request):
        assert str(request.url) == "https://api.openai.com/v1/chat/completions"
        assert request.extensions["timeout"]["read"] == 14
        assert request.extensions["timeout"]["connect"] == 18
        payload = json.loads(request.content)
        assert payload["store"] is False
        assert payload["response_format"]["type"] == "json_schema"
        prompts.append(json.loads(payload["messages"][-1]["content"]))
        reply = replies.pop(0)
        if isinstance(reply, httpx.Response):
            return reply
        if isinstance(reply, tuple):
            reply = [reply, ("发给大家看看", "把这一组放一起了，给你们翻翻。"), ("相册里的这些", "喜欢的话有空可以点开看看。")]
        return httpx.Response(200, json={
            "choices": [{"finish_reason": "stop", "message": {
                "content": json.dumps({"options": [
                    {"title": title, "description": description} for title, description in reply
                ]}),
            }}],
            "usage": {"prompt_tokens": 200, "completion_tokens": 40},
        })

    with httpx.Client(transport=httpx.MockTransport(respond)) as client:
        monkeypatch.setattr(ai_search, "openai_client", lambda _: client)
        yield prompts, replies


def add_media(db, title, *, description=None, owner=1, batch="", allowed=True, profile=None, taken_at=None, kind="photo"):
    media = Media(owner_id=owner, media_type=kind, status="active", title=title,
                  batch_name=batch, link_share_allowed=allowed, remark="私人备注", taken_at_local=taken_at)
    db.add(media)
    db.flush()
    if description:
        db.add(MediaSearchIndex(media_id=media.id, status="ready", description=description))
    if profile:
        db.add(MediaChild(media_id=media.id, child_id=profile))
    return media.id


def card_round(client, **scope):
    response = client.post("/api/shares/card-copy-options", json=scope)
    assert response.status_code == 200, response.text
    assert response.headers["Cache-Control"] == "no-store"
    return response.json()


def choose(round_data, index=0):
    return {"round_token": round_data["round_token"], "index": index}


def create_share(client, **scope):
    options = card_round(client, **scope)
    response = client.post("/api/shares", json={"card_copy": choose(options), **scope})
    assert response.status_code == 200, response.text
    return response.json()


def test_selected_cards_use_the_current_media_and_persist_for_link_previews(context, openai):
    prompts, replies = openai
    with context.db() as db:
        beach = add_media(db, "周末照片", description="海边沙滩上有一道贝壳排成的小路")
        woods = add_media(db, "雨后的森林")
        db.commit()
    replies.extend([
        ("海边的小路", "把沙滩上的贝壳和海风分享给你。"),
        ("雨后的林间", "一起看看雨后林间的片刻。"),
    ])
    client = context.client
    first = create_share(client, media_ids=[beach])
    second = create_share(client, media_ids=[woods])

    assert (first["card_title"], second["card_title"]) == ("海边的小路", "雨后的林间")
    assert prompts[0]["影像"] == [
        {"类型": "photo", "标题": "周末照片", "画面": "海边沙滩上有一道贝壳排成的小路", "关联人物": []},
    ]
    assert prompts[1]["影像"] == [{"类型": "photo", "标题": "雨后的森林", "画面": "", "关联人物": []}]
    assert client.get("/api/shares").json()[1]["card_description"] == first["card_description"]
    client.cookies.clear()
    link = f"/api/public/shares/{first['token']}"
    public = client.get(link).json()["share"]
    assert public["card_description"] == first["card_description"] and "card_copy" not in public
    page = client.get(link + "/page").text
    assert '<meta property="og:title" content="海边的小路">' in page
    assert f'<meta property="og:description" content="{first["card_description"]}">' in page
    assert len(prompts) == 2


def test_card_uses_each_files_people_and_respects_the_share_profile_filter(context, openai):
    prompts, replies = openai
    with context.db() as db:
        baby = Child(name="登记名", nickname="果果", relationship="孩子", profile_type="child")
        grandpa = Child(name="爷爷档案名", relationship="爷爷", profile_type="person")
        db.add_all([baby, grandpa])
        db.flush()
        baby_id, grandpa_id = baby.id, grandpa.id
        apple = add_media(db, "吃苹果", description="一名幼儿坐在椅子上咬了一口苹果", profile=baby_id)
        drawing = add_media(db, "画小船", description="一位长辈在桌旁画小船", profile=grandpa_id)
        hidden = add_media(db, "不允许分享的影像", allowed=False, profile=grandpa_id)
        db.commit()
    replies.append(("果果咬苹果", "果果咬了一口苹果，拍下来给你们看看。"))
    client = context.client
    created = create_share(client, media_ids=[apple, drawing])

    samples = {sample["标题"]: sample for sample in prompts[0]["影像"]}
    assert samples["吃苹果"]["画面"] == "一名幼儿坐在椅子上咬了一口苹果"
    assert samples["吃苹果"]["关联人物"] == [{"称呼": "果果", "类型": "孩子", "关系": "孩子"}]
    assert samples["画小船"]["关联人物"] == [{"称呼": "爷爷", "类型": "人物", "关系": "爷爷"}]
    assert "登记名" not in json.dumps(prompts[0], ensure_ascii=False)
    page = client.get(f"/api/public/shares/{created['token']}/page").text
    assert '<meta property="og:title" content="果果咬苹果">' in page

    with context.db() as db:
        db.add(MediaChild(media_id=apple, child_id=grandpa_id))
        db.commit()
    replies.append(("果果的苹果", "给大家看看果果吃苹果的样子。"))
    card_round(client, media_ids=[apple, drawing], profile_ids=[baby_id])
    assert [item["标题"] for item in prompts[1]["影像"]] == ["吃苹果"]
    assert [person["称呼"] for person in prompts[1]["影像"][0]["关联人物"]] == ["果果"]
    assert client.post("/api/shares/card-copy-options", json={"media_ids": [hidden]}).status_code == 422


def test_changed_person_label_invalidates_card_choices_and_public_copy(context, openai):
    prompts, replies = openai
    with context.db() as db:
        profile = Child(name="测试人物", nickname="元元", profile_type="child")
        db.add(profile)
        db.flush()
        profile_id = profile.id
        media_id = add_media(db, "公园", description="在公园挥手", profile=profile_id)
        db.commit()
    replies.extend([
        ("元元在公园", "元元挥了挥手，发给大家看看。"),
        ("冬冬在公园", "看冬冬挥手。"),
    ])
    client = context.client
    scope = {"media_ids": [media_id]}
    original = card_round(client, **scope)
    original_choice = {"card_copy": choose(original), **scope}
    share = client.post("/api/shares", json=original_choice).json()
    assert share["card_title"] == "元元在公园"

    with context.db() as db:
        db.get(Child, profile_id).nickname = "冬冬"
        db.commit()
    assert client.post("/api/shares", json=original_choice).status_code == 409
    link = f"/api/public/shares/{share['token']}"
    assert client.get(link).json()["share"]["card_title"] == "我们的家庭相册"

    card_round(client, previous_round=original["round_token"], **scope)
    assert "上一轮文案" not in prompts[-1]
    assert prompts[-1]["影像"][0]["关联人物"][0]["称呼"] == "冬冬"


def test_batch_copy_keeps_its_original_owner_scope_and_refreshes_the_sample(context, openai):
    prompts, replies = openai
    profile = child(context)["id"]
    batch = "假日野餐"
    with context.db() as db:
        mid = add_media(db, "草地上的野餐垫", owner=2, batch=batch, profile=profile)
        add_media(db, "管理员影像", batch=batch, profile=profile)
        add_media(db, "其他人物影像", owner=2, batch=batch)
        add_media(db, "已禁止分享的影像", owner=2, batch=batch, profile=profile, allowed=False)
        db.commit()
    client = context.client
    client.cookies.set("yearly_session", "member")
    client.headers["X-CSRF-Token"] = "csrf-member"
    replies.append(("草地午餐", "晒晒我们摆在草地上的野餐垫。"))
    first = create_share(client, batch_name=batch, title="家庭野餐", profile_ids=[profile])
    assert first["card_title"] == "家庭野餐"
    assert [item["标题"] for item in prompts[0]["影像"]] == ["草地上的野餐垫"]

    with context.db() as db:
        db.get(Media, mid).link_share_allowed = False
        add_media(db, "树荫下的餐桌", owner=2, batch=batch, profile=profile)
        db.commit()
    client.cookies.set("yearly_session", "admin")
    client.headers["X-CSRF-Token"] = "csrf-admin"
    replies.append(("树荫小聚", "来看看树荫下的小餐桌。"))
    copy_url = f"/api/shares/{first['id']}/copy"
    options = client.post(copy_url + "/card-copy-options", json={}).json()
    assert [option["title"] for option in options["options"]] == ["家庭野餐"] * 3
    response = client.post(copy_url, json={"hours": 12, "card_copy": choose(options)})
    assert response.status_code == 200, response.text
    copied = response.json()
    assert copied["card_title"] == "家庭野餐"
    assert copied["card_description"] == "来看看树荫下的小餐桌。"
    assert [item["标题"] for item in prompts[1]["影像"]] == ["树荫下的餐桌"]
    client.cookies.clear()
    link = f"/api/public/shares/{first['token']}"
    assert client.get(link).json()["share"]["card_description"] == "一起看看这批珍藏的回忆。"
    assert first["card_description"] not in client.get(link + "/page").text


def test_date_card_uses_only_the_eligible_diary_titles(context, openai):
    prompts, replies = openai
    with context.db() as db:
        db.add_all([
            Event(title="第一次种花", content="私人详细记录", created_by=1, start_at=datetime(2026, 5, 1)),
            Event(title="禁止分享的日记", created_by=1, start_at=datetime(2026, 5, 1), share_allowed=False),
            Event(title="去年冬天", created_by=1, start_at=datetime(2025, 12, 1)),
        ])
        db.commit()
    replies.append(("种花这一天", "一起回看种下小花的那一天。"))
    client = context.client
    item = create_share(client, start_date="2026-05-01", end_date="2026-05-02")
    assert item["card_title"] == "种花这一天"
    assert prompts[0] == {
        "日期": "2026-05-01",
        "影像": [],
        "日记标题": ["第一次种花"],
    }
    client.put("/api/timeline/days/2026-05-01/sharing", json={"share_allowed": False})
    link = f"/api/public/shares/{item['token']}"
    assert client.get(link).json()["share"]["card_title"] == "我们的家庭相册"


@pytest.mark.parametrize(("media_count", "diary_count", "broad"), [
    (8, 1, False),
    (9, 1, True),
    (8, 2, True),
])
def test_large_same_day_cards_use_totals_instead_of_isolated_scenes(context, openai, media_count, diary_count, broad):
    prompts, replies = openai
    day = datetime(2026, 5, 1)
    with context.db() as db:
        for n in range(media_count):
            add_media(db, f"照片 {n}", taken_at=day, description="在桌旁画画")
        add_media(db, "不允许分享的照片", taken_at=day, allowed=False)
        db.add_all([Event(title=f"日记 {n}", content="", created_by=1, start_at=day) for n in range(diary_count)])
        db.add(Event(title="不允许分享的日记", content="", created_by=1, start_at=day, share_allowed=False))
        db.commit()
    replies.append(("照片和日记", "把照片和日记放在一起，发给大家看看。"))

    item = create_share(context.client, start_date="2026-05-01", end_date="2026-05-01")

    assert item["card_title"] == "照片和日记"
    assert "不允许分享" not in json.dumps(prompts[0], ensure_ascii=False)
    if broad:
        assert prompts[0] == {
            "实际归档日期范围": ["2026-05-01", "2026-05-01"],
            "有内容的日期数": 1,
            "内容数量": {"照片": media_count, "日记": diary_count},
            "关联人物": [],
            "跨多日反复出现的活动": [],
        }
    else:
        assert len(prompts[0]["影像"]) == media_count
        assert {row["画面"] for row in prompts[0]["影像"]} == {"在桌旁画画"}
        assert len(prompts[0]["日记标题"]) == diary_count


def test_whole_timeline_card_reflects_every_filtered_day_and_person(context, openai):
    prompts, replies = openai
    with context.db() as db:
        baby = Child(name="登记名", nickname="果果", relationship="孩子", profile_type="child")
        grandpa = Child(name="长辈登记名", relationship="爷爷", profile_type="person")
        db.add_all([baby, grandpa])
        db.flush()
        baby_id, grandpa_id = baby.id, grandpa.id
        first = add_media(db, "读绘本", taken_at=datetime(2025, 1, 3), profile=grandpa_id)
        add_media(db, "", description="从凉亭旁散步经过", kind="video", taken_at=datetime(2025, 8, 1), profile=grandpa_id)
        add_media(db, "", description="牵着手在树荫下散步", kind="live_photo", taken_at=datetime(2026, 6, 1), profile=baby_id)
        for index in range(20):
            add_media(db, f"咬苹果连拍 {index}", description="一名幼儿正在咬苹果",
                      taken_at=datetime(2026, 12, 3, 16), profile=baby_id)
        add_media(db, "不属于所选人物", taken_at=datetime(2024, 1, 1))
        add_media(db, "禁止分享的影像", taken_at=datetime(2024, 1, 2), profile=grandpa_id, allowed=False)
        diary = Event(title="第一次见海", content="", created_by=1, start_at=datetime(2026, 6, 1))
        db.add(diary)
        db.flush()
        db.add(EventChild(event_id=diary.id, child_id=baby_id))
        db.add(Event(title="无关日记", content="", created_by=1, start_at=datetime(2026, 12, 4)))
        db.commit()
    replies.append([
        ("果果的相册", "把果果和爷爷的照片整理出来了。"),
        ("家里的相册", "这些都是爷爷的照片。"),
        ("果果和爷爷的相册", "把果果和爷爷的照片、小视频和日记放在一起，给家里人翻翻。"),
        ("发给大家看看", "把这一组放一起了，给你们翻翻。"),
        ("相册里的这些", "选了一组照片和视频，顺手发给大家。"),
    ])

    client = context.client
    share = create_share(client, start_date="2024-01-01", end_date="2026-12-04", profile_ids=[baby_id, grandpa_id])

    assert prompts[0] == {
        "实际归档日期范围": ["2025-01-03", "2026-12-03"],
        "有内容的日期数": 4,
        "内容数量": {"照片": 22, "小视频": 1, "日记": 1},
        "关联人物": [
            {"称呼": "果果", "类型": "孩子", "关系": "孩子", "关联影像数": 21},
            {"称呼": "爷爷", "类型": "人物", "关系": "爷爷", "关联影像数": 2},
        ],
        "跨多日反复出现的活动": [],
    }
    link = f"/api/public/shares/{share['token']}"
    assert client.get(link).json()["share"]["card_title"] == share["card_title"] == "果果和爷爷的相册"
    with context.db() as db:
        db.get(Media, first).link_share_allowed = False
        db.commit()
    assert client.get(link).json()["share"]["card_description"] == "一起翻翻这些日子里的回忆。"


def test_common_activity_can_support_copy_but_cannot_be_the_collection_title(context, openai):
    prompts, replies = openai
    with context.db() as db:
        media_ids = [
            add_media(db, "", description="在树荫下散步", taken_at=datetime(2026, 4, day))
            for day in (1, 5, 19)
        ]
        media_ids.append(add_media(db, "画画", taken_at=datetime(2026, 4, 1)))
        db.commit()
    replies.append([
        ("全家散步合集", "拍了不少散步的画面，发来给大家。"),
        ("这组照片", "找了些照片放在一块儿，给家里人翻翻。"),
        ("平时拍的照片", "有散步时随手拍的，也有别的日常。"),
        ("发些照片给大家", "有空看看这组照片。"),
    ])

    options = card_round(context.client, media_ids=media_ids)["options"]

    assert prompts[0]["跨多日反复出现的活动"] == [{"活动": "散步", "涉及日期数": 3, "涉及内容数": 3}]
    assert [option["title"] for option in options] == ["这组照片", "平时拍的照片", "发些照片给大家"]


def test_retry_after_the_timeline_grows_does_not_reuse_the_single_scene(context, openai):
    prompts, replies = openai
    scope = {"start_date": "2025-01-01", "end_date": "2026-12-04"}
    with context.db() as db:
        add_media(db, "咬苹果", description="孩子咬了一口苹果", taken_at=datetime(2026, 12, 3))
        db.commit()
    replies.append(("咬苹果的宝宝", "宝宝咬了一口苹果，发给大家看看。"))
    narrow = card_round(context.client, **scope)
    assert prompts[0]["影像"][0]["画面"] == "孩子咬了一口苹果"

    with context.db() as db:
        add_media(db, "搭积木", taken_at=datetime(2025, 5, 1))
        db.commit()
    replies.append(("这些日子的照片", "把不同时候拍的照片放在一起，给大家翻翻。"))
    card_round(context.client, **scope, previous_round=narrow["round_token"])

    assert prompts[1]["内容数量"] == {"照片": 2}
    assert "上一轮文案" not in prompts[1]
    assert "咬苹果" not in json.dumps(prompts[1], ensure_ascii=False)


def test_opt_out_unavailable_provider_and_empty_scope_keep_normal_sharing(context, openai, monkeypatch):
    prompts, replies = openai
    with context.db() as db:
        mid = add_media(db, "公园")
        blocked = add_media(db, "不允许分享的照片", allowed=False)
        db.commit()
    client = context.client
    options = "/api/shares/card-copy-options"
    assert client.post(options, json={"media_ids": [blocked]}).status_code == 422
    empty = client.post(options, json={"start_date": "2026-01-01", "end_date": "2026-01-01"})
    assert empty.status_code == 422 and not prompts

    replies.append(httpx.Response(503))
    failed = client.post(options, json={"media_ids": [mid]})
    assert failed.status_code == 502 and client.get("/api/shares").json() == []
    default = client.post("/api/shares", json={"media_ids": [mid]}).json()
    assert default["card_description"] == "挑了些喜欢的瞬间，想和你分享。"
    assert client.get(f"/api/public/shares/{default['token']}/dates").json()["total"] == 1

    monkeypatch.setattr(settings(), "ai_search_enabled", False)
    disabled = client.post(options, json={"media_ids": [mid]})
    assert disabled.status_code == 503 and len(prompts) == 1


def test_regeneration_offers_three_new_choices_and_only_creates_the_selected_share(context, openai):
    prompts, replies = openai
    with context.db() as db:
        media_id = add_media(db, "阳台上的猫晒太阳")
        db.commit()
    replies.extend([
        [("阳台上的猫", "拍到猫在晒太阳，发来给大家看看。"),
         ("晒太阳的照片", "猫在阳台上待了会儿，拍下来给你们看。"),
         ("猫咪的照片", "有空翻翻这张猫咪晒太阳的照片。")],
        [("给你们看看猫", "发张阳台上的猫咪照片。"),
         ("猫在晒太阳", "拍下它在阳台晒着太阳的样子。"),
         ("一张阳台照片", "一会儿有空，看看阳台上晒太阳的小猫。")],
    ])
    client = context.client
    first = card_round(client, media_ids=[media_id])
    second = card_round(client, media_ids=[media_id], previous_round=first["round_token"])
    assert len(first["options"]) == len(second["options"]) == 3
    assert prompts[-1]["上一轮文案"] == first["options"]
    assert client.get("/api/shares").json() == []

    response = client.post("/api/shares", json={"media_ids": [media_id], "card_copy": choose(second, 1)})
    assert response.status_code == 200, response.text
    created = response.json()
    assert len(client.get("/api/shares").json()) == 1 and len(prompts) == 2
    assert (created["card_title"], created["card_description"]) == ("猫在晒太阳", "拍下它在阳台晒着太阳的样子。")
    preview = client.get(f"/api/public/shares/{created['token']}/page").text
    assert "拍下它在阳台晒着太阳的样子。" in preview and "发张阳台上的猫咪照片。" not in preview


def test_undated_collection_skips_unsupported_capture_times(context, openai):
    _, replies = openai
    with context.db() as db:
        media_ids = [add_media(db, f"照片 {index}") for index in range(10)]
        db.commit()
    replies.append([
        ("最新拍的照片", "把这几天的照片发来给大家看看。"),
        ("发些照片", "挑了一些照片，发给你们看看。"),
        ("翻翻这个相册", "照片放在一起了，有空可以翻翻。"),
        ("家里的相册", "把照片收在一起了，顺手发给大家。"),
    ])

    options = card_round(context.client, media_ids=media_ids)["options"]

    assert [option["title"] for option in options] == ["发些照片", "翻翻这个相册", "家里的相册"]


def test_selection_rechecks_scope_signature_and_current_share_permissions(context, openai):
    _, replies = openai
    with context.db() as db:
        db.add(Event(title="种花", content="", created_by=1, start_at=datetime(2026, 5, 1)))
        db.commit()
    replies.append(("种花这一天", "发给大家看看种下的花。"))
    scope = {"start_date": "2026-05-01", "end_date": "2026-05-01"}
    client = context.client
    options = card_round(client, **scope)
    choice = choose(options)
    wrong_scope = {**scope, "end_date": "2026-05-02", "card_copy": choice}
    assert client.post("/api/shares", json=wrong_scope).status_code == 422
    signature = choice["round_token"]
    changed_token = {**choice, "round_token": signature[:-1] + ("0" if signature[-1] != "0" else "1")}
    assert client.post("/api/shares", json={**scope, "card_copy": changed_token}).status_code == 422
    client.put("/api/timeline/days/2026-05-01/sharing", json={"share_allowed": False})
    assert client.post("/api/shares", json={**scope, "card_copy": choice}).status_code == 409
    assert client.get("/api/shares").json() == []


@pytest.mark.parametrize("provider_options", [
    [("海边", "发给大家看看。")],
    [("海边", "发给大家看看。"), ("沙滩", "发给大家看看。"), ("玩沙", "看看这张照片。")],
    [("海边", "发给大家看看。"), ("海边", "给你们发张海边的照片。"), ("玩沙", "看看这张照片。")],
])
def test_incomplete_or_duplicate_options_leave_the_share_unsaved(context, openai, provider_options):
    _, replies = openai
    with context.db() as db:
        media_id = add_media(db, "沙滩")
        db.commit()
    replies.append(provider_options)
    response = context.client.post("/api/shares/card-copy-options", json={"media_ids": [media_id]})
    assert response.status_code == 502
    assert context.client.get("/api/shares").json() == []
